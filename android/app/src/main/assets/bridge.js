// Injected into the PocketRisu page at document start (main frame, server
// origin only). Shared logic with ios/App/BridgeScript.swift.
//
// 3-tier generation detection (automatically picks the most accurate source):
//   1. Patched PocketRisu (`pocketrisu:generation` CustomEvent): exact stage,
//      character/model name, <Thoughts> detection, Lightboard extras, stop & deep-link.
//   2. Stock PocketRisu server jobs (`/api/model-jobs…` fetch hook): tracks
//      server-managed generations across page reloads.
//   3. Stock PocketRisu DOM fallback (`MutationObserver` on `.loadmove` spinner):
//      covers plugin providers (e.g. Provider Manager) and classic direct requests
//      with zero server modifications.
//
// Nothing the page does is changed: responses are cloned, never consumed.
// `window.__pocketRisuStrongKeepAlive` is set by the app in a line before this.
(() => {
  if (window.__pocketRisuBridge) return;
  window.__pocketRisuBridge = true;
  // Ask the page for progress (it reads the answer from the chat).
  window.__pocketRisuNative = true;

  // window.pocketrisu is the app's WebMessageListener (server origin only).
  const post = (msg) => {
    try { window.pocketrisu.postMessage(JSON.stringify(msg)); } catch (e) {}
  };

  /** jobId -> { chars, tail, thought, lastStatus, upstreamFailed, ended, sentAt, timer } */
  const jobs = new Map();
  const TAIL = 280;

  // The page announces generations itself: the job watch below stays out.
  const pageAnnounces = () => window.__pocketRisuGenerationEvents === true;

  const hasActiveModelJob = () => {
    for (const j of jobs.values()) if (!j.ended) return true;
    return false;
  };

  const mainJobStage = () => (domWatch.currentStage() === 4 ? 4 : 3);

  const track = (jobId, model) => {
    if (!jobId || jobs.has(jobId) || pageAnnounces()) return;
    if (domWatch.isActive()) domWatch.yieldToModelJob();
    jobs.set(jobId, { chars: 0, tail: '', thought: false, lastStatus: 'running',
                      upstreamFailed: false, ended: false, sentAt: 0, timer: null });
    post({ type: 'start', jobId, model: model || '', stage: mainJobStage() });
    keepAlive.update();
  };

  const sendProgress = (jobId, force) => {
    const job = jobs.get(jobId);
    if (!job || job.ended) return;
    const now = Date.now();
    if (!force && now - job.sentAt < 800) {
      if (!job.timer) job.timer = setTimeout(() => { job.timer = null; sendProgress(jobId, true); }, 800);
      return;
    }
    job.sentAt = now;
    const stage = mainJobStage();
    post({
      type: 'progress',
      jobId,
      chars: job.chars,
      preview: job.tail,
      thinking: job.thought && job.chars === 0,
      extras: stage === 4,
      stage,
    });
  };

  const end = (jobId, status) => {
    const job = jobs.get(jobId);
    if (!job || job.ended) return;
    job.ended = true;
    if (job.timer) { clearTimeout(job.timer); job.timer = null; }
    post({ type: 'end', jobId, status, chars: job.chars, preview: job.tail });
    keepAlive.update();
    setTimeout(() => jobs.delete(jobId), 60000);
  };

  // ---- answer text out of provider payloads (OpenAI, Anthropic, Gemini, Responses API) ----
  const extract = (obj, out) => {
    if (!obj || typeof obj !== 'object') return;
    if (Array.isArray(obj)) { for (const o of obj) extract(o, out); return; }

    if (Array.isArray(obj.choices)) {
      for (const c of obj.choices) {
        const d = c && (c.delta || c.message);
        if (!d) continue;
        if (typeof d.content === 'string') out.text += d.content;
        else if (Array.isArray(d.content)) for (const p of d.content) if (p && typeof p.text === 'string') out.text += p.text;
        if (d.reasoning_content || d.reasoning) out.thought = true;
      }
    }
    if (obj.type === 'content_block_delta' && obj.delta) {
      if (typeof obj.delta.text === 'string') out.text += obj.delta.text;
      if (typeof obj.delta.thinking === 'string') out.thought = true;
    }
    if (obj.type === 'message' && Array.isArray(obj.content)) {
      for (const b of obj.content) {
        if (b && b.type === 'text' && typeof b.text === 'string') out.text += b.text;
        else if (b && (b.type === 'thinking' || b.type === 'output_text') && typeof b.text === 'string') {
          if (b.type === 'output_text') out.text += b.text; else out.thought = true;
        }
      }
    }
    if (typeof obj.type === 'string') {
      if (obj.type === 'response.output_text.delta' && typeof obj.delta === 'string') out.text += obj.delta;
      if (obj.type.startsWith('response.reasoning')) out.thought = true;
    }
    if (Array.isArray(obj.output)) {
      for (const item of obj.output) {
        if (item && item.type === 'message' && Array.isArray(item.content)) {
          for (const p of item.content) if (p && typeof p.text === 'string') out.text += p.text;
        }
      }
    }
    const cands = obj.candidates || (obj.response && obj.response.candidates);
    if (Array.isArray(cands)) {
      for (const c of cands) {
        const parts = c && c.content && c.content.parts;
        if (!Array.isArray(parts)) continue;
        for (const p of parts) {
          if (!p) continue;
          if (p.thought) { out.thought = true; continue; }
          if (typeof p.text === 'string') out.text += p.text;
        }
      }
    }
  };

  const addText = (job, text) => {
    if (!text) return;
    job.chars += text.length;
    job.tail = (job.tail + text).slice(-TAIL);
  };

  /** Reads a clone of one journal connection. The journal replays from byte 0
   *  on every attach, so each connection starts the count over. */
  const readStream = async (jobId, res) => {
    const job = jobs.get(jobId);
    if (!job || !res.body) return;
    job.chars = 0; job.tail = ''; job.thought = false;
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let pending = '';
    let sawSse = false;
    let whole = '';
    const handleLine = (line) => {
      const m = /^data:\s?(.*)$/.exec(line);
      if (!m) return;
      sawSse = true;
      const data = m[1].trim();
      if (!data || data === '[DONE]') return;
      try {
        const out = { text: '', thought: false };
        extract(JSON.parse(data), out);
        if (out.thought) job.thought = true;
        addText(job, out.text);
      } catch (e) {}
    };
    try {
      while (true) {
        const { done, value } = await reader.read();
        if (done) break;
        const chunk = decoder.decode(value, { stream: true });
        if (!sawSse && whole.length < 8000000) whole += chunk;
        pending += chunk;
        const lines = pending.split(/\r?\n/);
        pending = lines.pop();
        for (const line of lines) handleLine(line);
        sendProgress(jobId, false);
      }
      const flush = decoder.decode();
      if (flush) {
        if (!sawSse && whole.length < 8000000) whole += flush;
        pending += flush;
      }
      if (pending) handleLine(pending);
      if (!sawSse && whole) {
        try {
          const out = { text: '', thought: false };
          extract(JSON.parse(whole), out);
          job.chars = 0; job.tail = '';
          if (out.thought) job.thought = true;
          addText(job, out.text);
        } catch (e) {}
      }
      sendProgress(jobId, true);
    } catch (e) {
      // the page's own copy decides what a broken connection means
    }
  };

  // ---- keep the page itself awake while a generation runs (optional) ----
  // Web Audio, not an <audio> element: a media element registers a media
  // session (a player in the notification shade and the Now Bar) and takes
  // audio focus from other apps.
  const keepAlive = (() => {
    let ctx = null, source = null;
    const running = () => {
      if (announced.size > 0) return true;
      if (domWatch.isActive()) return true;
      for (const j of jobs.values()) if (!j.ended) return true;
      return false;
    };
    const start = () => {
      const AC = window.AudioContext || window.webkitAudioContext;
      if (!AC) return;
      if (!ctx) {
        ctx = new AC();
        ctx.addEventListener('statechange', () => {
          if (ctx && ctx.state !== 'running' && running() && window.__pocketRisuStrongKeepAlive) {
            ctx.resume().catch(() => {});
          }
        });
      }
      if (!source) {
        // 20 Hz sine at 0.002 (~ -57 dBFS): below human hearing, safely above
        // Chromium's -72.25 dBFS silence threshold so timers stay unthrottled.
        const sr = ctx.sampleRate;
        const buffer = ctx.createBuffer(1, sr, sr);
        const data = buffer.getChannelData(0);
        const omega = 2 * Math.PI * 20 / sr;
        for (let i = 0; i < data.length; i++) data[i] = Math.sin(omega * i) * 0.002;
        source = ctx.createBufferSource();
        source.buffer = buffer;
        source.loop = true;
        source.connect(ctx.destination);
        source.start();
      }
      ctx.resume().catch(() => {});
    };
    const stop = () => {
      if (source) { try { source.stop(); } catch (e) {} source.disconnect(); source = null; }
      if (ctx) ctx.suspend().catch(() => {});
    };
    return {
      isRunning: running,
      stop,
      update() {
        if (!window.__pocketRisuStrongKeepAlive) {
          try { stop(); } catch (e) {}
          return;
        }
        try { running() ? start() : stop(); } catch (e) {}
      }
    };
  })();
  window.__pocketRisuSetStrongKeepAlive = (enabled) => {
    window.__pocketRisuStrongKeepAlive = !!enabled;
    try { keepAlive.update(); } catch (e) {}
  };

  // ---- background rAF fallback while generating ----
  // PocketRisu coalesces streaming chunks through requestAnimationFrame, which
  // Chromium pauses while the app is backgrounded/locked. Without this shim,
  // chat.message stays empty until streaming finishes right before Lightboard.
  (() => {
    const origRAF = window.requestAnimationFrame ? window.requestAnimationFrame.bind(window) : null;
    const origCAF = window.cancelAnimationFrame ? window.cancelAnimationFrame.bind(window) : null;
    if (!origRAF || !origCAF) return;
    let nextId = 1;
    const pending = new Map(); // syntheticId -> { kind: 'raf'|'timer', realId, cb }
    window.requestAnimationFrame = (cb) => {
      if (typeof cb !== 'function') return origRAF(cb);
      const id = nextId++;
      if (document.hidden && keepAlive.isRunning()) {
        const realId = setTimeout(() => {
          pending.delete(id);
          cb(performance.now());
        }, 125);
        pending.set(id, { kind: 'timer', realId, cb });
      } else {
        const realId = origRAF((ts) => {
          pending.delete(id);
          cb(ts);
        });
        pending.set(id, { kind: 'raf', realId, cb });
      }
      return id;
    };
    window.cancelAnimationFrame = (id) => {
      const entry = pending.get(id);
      if (!entry) return origCAF(id);
      pending.delete(id);
      if (entry.kind === 'timer') clearTimeout(entry.realId);
      else origCAF(entry.realId);
    };
    document.addEventListener('visibilitychange', () => {
      if (!document.hidden || !keepAlive.isRunning()) return;
      for (const [id, entry] of Array.from(pending.entries())) {
        if (entry.kind !== 'raf') continue;
        origCAF(entry.realId);
        const realId = setTimeout(() => {
          pending.delete(id);
          entry.cb(performance.now());
        }, 125);
        pending.set(id, { kind: 'timer', realId, cb: entry.cb });
      }
    });
  })();

  // ---- generations the page announces (Bridge Protocol v2) ----
  const announced = new Set();
  window.addEventListener('pocketrisu:generation', (event) => {
    const d = event.detail;
    if (!d || typeof d.id !== 'string') return;
    const jobId = 'chat:' + d.id;
    if (d.type === 'start') {
      announced.add(d.id);
      post({
        type: 'start',
        jobId,
        model: typeof d.model === 'string' ? d.model : '',
        title: typeof d.title === 'string' ? d.title : '',
        stage: Number(d.stage) || 0,
        avatar: typeof d.avatar === 'string' ? d.avatar : '',
      });
    } else if (d.type === 'progress') {
      const thoughtPreview = typeof d.thoughtPreview === 'string'
        ? d.thoughtPreview.replace(/\s+/g, ' ').trim().slice(-120)
        : '';
      post({
        type: 'progress',
        jobId,
        chars: Number(d.chars) || 0,
        preview: typeof d.preview === 'string' ? d.preview : '',
        thinking: !!d.thinking,
        extras: !!d.extras,
        stage: Number(d.stage) || 0,
        phase: typeof d.phase === 'string' ? d.phase : '',
        model: typeof d.model === 'string' ? d.model : '',
        thoughtChars: Number(d.thoughtChars) || 0,
        thoughtPreview,
        countUnit: typeof d.countUnit === 'string' ? d.countUnit : '',
        speed: typeof d.speed === 'number' && Number.isFinite(d.speed) ? d.speed : null,
        toolName: typeof d.toolName === 'string' ? d.toolName : '',
        retryInfo: typeof d.retryInfo === 'string' ? d.retryInfo : '',
      });
    } else if (d.type === 'end') {
      announced.delete(d.id);
      post({
        type: 'end',
        jobId,
        status: d.status,
        chars: Number(d.chars) || 0,
        preview: typeof d.preview === 'string' ? d.preview : '',
        thoughtChars: Number(d.thoughtChars) || 0,
        countUnit: typeof d.countUnit === 'string' ? d.countUnit : '',
      });
    }
    keepAlive.update();
  });

  // ---- recent chats sync for home screen widget (Bridge Protocol v2.1) ----
  window.addEventListener('pocketrisu:recent-chats', (event) => {
    const d = event && event.detail;
    const rawItems = Array.isArray(d) ? d : (d && Array.isArray(d.items) ? d.items : null);
    if (!rawItems) return;
    const items = rawItems.slice(0, 8).map((it) => ({
      chaId: it && typeof it.chaId === 'string' ? it.chaId : '',
      chatId: it && typeof it.chatId === 'string' ? it.chatId : '',
      name: it && typeof it.name === 'string' ? it.name.slice(0, 80) : '',
      chatName: it && typeof it.chatName === 'string' ? it.chatName.slice(0, 80) : '',
      lastInteraction: it && typeof it.lastInteraction === 'number' && Number.isFinite(it.lastInteraction) ? it.lastInteraction : 0,
    })).filter((it) => it.chaId);
    post({ type: 'recent-chats', items });
  });

  // ---- fetch hook ----
  const origFetch = window.fetch.bind(window);

  const pathOf = (input) => {
    try {
      const raw = typeof input === 'string' ? input : (input instanceof URL ? input.href : input.url);
      const u = new URL(raw, location.href);
      return u.origin === location.origin ? u.pathname : null;
    } catch (e) { return null; }
  };
  const methodOf = (input, init) =>
    String((init && init.method) || (input && typeof input === 'object' && input.method) || 'GET').toUpperCase();

  window.fetch = function (input, init) {
    const path = pathOf(input);
    const promise = origFetch(input, init);
    if (!path || !path.startsWith('/api/model-jobs')) return promise;
    const method = methodOf(input, init);
    const rest = path.slice('/api/model-jobs'.length).split('/').filter(Boolean);

    try {
      if (rest.length === 0 && method === 'POST') {
        let req = null;
        try { req = JSON.parse(init && typeof init.body === 'string' ? init.body : 'null'); } catch (e) {}
        if (req && (req.kind || 'main') === 'main') {
          promise.then((res) => {
            if (res.ok || res.status === 409) {
              res.clone().json().then((j) => track(j && j.jobId, req.modelLabel || req.model)).catch(() => {});
            }
          }).catch(() => {});
        }
      } else if (rest.length === 0 && method === 'GET') {
        promise.then((res) => {
          if (!res.ok) return;
          res.clone().json().then((j) => {
            for (const job of (j && j.jobs) || []) {
              if (job.kind === 'main' && job.status === 'running') track(job.id, job.modelLabel || job.model);
            }
          }).catch(() => {});
        }).catch(() => {});
      } else if (rest.length === 2 && rest[1] === 'stream' && method === 'GET' && jobs.has(rest[0])) {
        const id = rest[0];
        promise.then((res) => {
          const job = jobs.get(id);
          if (!job) return;
          const up = Number(res.headers.get('x-model-job-upstream-status'));
          if (up >= 400) job.upstreamFailed = true;
          if (res.ok) readStream(id, res.clone());
        }).catch(() => {});
      } else if (rest.length === 2 && rest[1] === 'claim' && method === 'POST' && jobs.has(rest[0])) {
        const job = jobs.get(rest[0]);
        end(rest[0], job.lastStatus === 'failed' || job.upstreamFailed ? 'failed' : 'done');
      } else if (rest.length === 1 && method === 'DELETE' && jobs.has(rest[0])) {
        end(rest[0], 'stopped');
      } else if (rest.length === 1 && method === 'GET' && jobs.has(rest[0])) {
        const id = rest[0];
        promise.then((res) => {
          if (!res.ok) return;
          res.clone().json().then((j) => {
            const status = j && (j.status || (j.job && j.job.status));
            if (!status) return;
            const job = jobs.get(id);
            if (!job) return;
            job.lastStatus = status;
            if (status === 'aborted') end(id, 'stopped');
          }).catch(() => {});
        }).catch(() => {});
      }
    } catch (e) {}
    return promise;
  };

  // ---- Tier 3: Stock PocketRisu DOM observer fallback ----
  // Detects generations when the server does not emit `pocketrisu:generation`
  // and the request does not use `/api/model-jobs` (e.g. plugin providers).
  // Also reads Provider Manager's `#yumi-flotting-window` and
  // `<details data-pm-thinking="v1">` so thinking/tool/writing work on stock servers.
  const domWatch = (() => {
    let seq = 0;
    let active = null; // { jobId, baseIdx, baseText, lastSig, lastThoughtChars, aborted, endTimer, pollTimer }

    const findSpinner = () => document.querySelector('button[aria-labelledby="cancel"] .loadmove');
    const stageOf = (el) => {
      if (!el || !el.className) return 0;
      const m = /chat-process-stage-([1-4])/.exec(String(el.className));
      return m ? Number(m[1]) : 0;
    };
    const currentStage = () => stageOf(findSpinner());

    const readProviderManager = () => {
      try {
        const outer = document.querySelector('.yumi-flotting-window');
        if (outer) {
          if (outer.style && outer.style.display === 'none') return null;
          const oStyle = window.getComputedStyle(outer);
          if (oStyle.display === 'none' || oStyle.visibility === 'hidden' || Number(oStyle.opacity) === 0) return null;
        }
        const el = document.querySelector('.yumi-flotting-window .pm-floating-window')
          || document.querySelector('.pm-floating-window')
          || outer
          || document.getElementById('yumi-flotting-window');
        if (!el) return null;
        const style = window.getComputedStyle(el);
        if (style.display === 'none' || style.visibility === 'hidden' || Number(style.opacity) === 0) return null;
        const primaryCard = el.firstElementChild || el;
        const raw = (primaryCard.innerText || primaryCard.textContent || '').trim();
        if (!raw) return null;

        let phase = '';
        let retryInfo = '';
        let toolName = '';
        let speed = null;
        let countUnit = '';
        let thoughtChars = 0;
        let pmChars = 0;
        let model = '';

        const retryMatch = /(?:재시도(?:\s*중)?|retrying?)\s*(?:\(?\s*(\d+\s*\/\s*\d+)\s*\)?)?/i.exec(raw);
        if (retryMatch) {
          retryInfo = retryMatch[1] ? ('재시도 ' + retryMatch[1].replace(/\s+/g, '')) : '재시도중';
        }

        if (/도구\s*호출|툴\s*호출|tool\s*call/i.test(raw)) {
          phase = 'tool';
          const tm = /(?:도구\s*호출|툴\s*호출|도구|tool\s*call|tool)\s*[:：(\[]\s*([^\n)\],|·•]+)/i.exec(raw);
          if (tm && tm[1]) toolName = tm[1].trim().slice(0, 48);
        } else if (/재접속(?:\s*중)?|재연결(?:\s*중)?|reconnect/i.test(raw)) {
          phase = 'reconnecting';
        } else if (retryMatch) {
          phase = 'reconnecting';
        } else if (/추론\s*중|생각\s*중|thinking|reasoning/i.test(raw)) {
          phase = 'thinking';
        } else if (/출력\s*중|응답\s*중|생성\s*중|writing|streaming/i.test(raw)) {
          phase = 'writing';
        } else if (/대기\s*중|요청\s*중|연결\s*중|waiting|connecting/i.test(raw)) {
          phase = 'waiting';
        }

        const speedMatch = /([\d,]+(?:\.\d+)?)\s*(t\/s|tok\/s|tokens?\/s|tps|자\/초|c\/s|cps|chars?\/s)/i.exec(raw);
        if (speedMatch) {
          const v = parseFloat(speedMatch[1].replace(/,/g, ''));
          if (Number.isFinite(v) && v > 0) speed = Math.round(v);
          countUnit = /자|c\/s|cps|char/i.test(speedMatch[2]) ? 'chars' : 'tokens';
        }

        const withoutSpeed = raw.replace(/[\d,]+(?:\.\d+)?\s*(?:t\/s|tok\/s|tokens?\/s|tps|자\/초|c\/s|cps|chars?\/s)/gi, ' ');
        const countMatch = /([\d,]+(?:\.\d+)?)\s*(k)?\s*(t|tok|tokens?|토큰|자|chars?)(?![\w/])/i.exec(withoutSpeed);
        if (countMatch) {
          let n = parseFloat(countMatch[1].replace(/,/g, ''));
          if (countMatch[2]) n *= 1000;
          if (Number.isFinite(n) && n >= 0) {
            const count = Math.round(n);
            const u = /자|char/i.test(countMatch[3]) ? 'chars' : 'tokens';
            if (!countUnit) countUnit = u;
            if (phase === 'thinking') thoughtChars = count;
            else if (phase === 'writing') pmChars = count;
          }
        }

        const modelEl = el.querySelector('[data-pm-model], [data-model], .pm-model, .model-name');
        if (modelEl) {
          model = (modelEl.textContent || '').trim().slice(0, 48);
        } else {
          const lines = raw.split(/\r?\n/).map((s) => s.trim()).filter(Boolean);
          for (const line of lines) {
            if (line.length < 2 || line.length > 48) continue;
            if (/추론|출력|응답|생성|도구|툴|재접속|재연결|재시도|대기|요청|연결|t\/s|tok\/s|자\/초/i.test(line)) continue;
            if (/^[\d:.,\s%s초ms]+$/i.test(line)) continue;
            if (/[A-Za-z]/.test(line)) {
              model = line;
              break;
            }
          }
        }

        return { phase, retryInfo, toolName, speed, countUnit, thoughtChars, pmChars, model };
      } catch (e) {
        return null;
      }
    };

    const readNewestChat = () => {
      const nodes = document.querySelectorAll('.risu-chat');
      if (!nodes.length) return { idx: -1, text: '', name: '', hasThoughts: false, thoughtLen: 0, hasError: false };
      let best = nodes[nodes.length - 1];
      let bestIdx = -1;
      for (const el of nodes) {
        const rawIdx = el.getAttribute('data-chat-index');
        const idx = rawIdx !== null ? Number(rawIdx) : -1;
        if (!Number.isNaN(idx) && idx >= bestIdx) { bestIdx = idx; best = el; }
      }
      const hasError = !!best.querySelector('.risu-error, .x-risu-risu-error');
      const bodyEl = best.querySelector('.chattext') || best;
      const pmThinkingEl = bodyEl.querySelector('details[data-pm-thinking="v1"], details[data-pm-thinking]');
      const thoughtEl = pmThinkingEl || bodyEl.querySelector('details');
      const hasThoughts = !!thoughtEl;
      let thoughtLen = 0;
      let thoughtText = '';
      if (thoughtEl) {
        try {
          const tClone = thoughtEl.cloneNode(true);
          tClone.querySelectorAll('summary, script, style').forEach((n) => n.remove());
          thoughtText = (tClone.textContent || '').replace(/\s+/g, ' ').trim();
          thoughtLen = thoughtText.length;
        } catch (e) {}
      }
      let text = '';
      try {
        const clone = bodyEl.cloneNode(true);
        clone.querySelectorAll('details, .risu-error, .x-risu-risu-error, script, style, button').forEach((n) => n.remove());
        text = (clone.textContent || '').replace(/\s+/g, ' ').trim();
      } catch (e) {}
      let name = '';
      const nameEl = best.querySelector('span.text-lg, span.text-xl');
      if (nameEl) name = (nameEl.textContent || '').trim();
      return { idx: bestIdx, text, name, hasThoughts, thoughtLen, thoughtText, hasError };
    };

    const readCharacterAvatar = () => {
      try {
        const nodes = document.querySelectorAll('.risu-chat');
        let img = null;
        for (let i = nodes.length - 1; i >= 0; i--) {
          const el = nodes[i];
          if (el.querySelector('.justify-end')) continue;
          const cand = el.querySelector('img');
          if (cand && cand.complete && cand.naturalWidth > 0) { img = cand; break; }
        }
        if (!img) return '';
        const canvas = document.createElement('canvas');
        canvas.width = 48;
        canvas.height = 48;
        const ctx = canvas.getContext('2d');
        if (!ctx) return '';
        const sw = img.naturalWidth, sh = img.naturalHeight;
        const side = Math.min(sw, sh);
        const sx = (sw - side) / 2, sy = (sh - side) / 2;
        ctx.drawImage(img, sx, sy, side, side, 0, 0, 48, 48);
        for (const q of [0.65, 0.45, 0.3]) {
          const dataUrl = canvas.toDataURL('image/jpeg', q);
          const b64 = dataUrl.replace(/^data:image\/jpeg;base64,/, '');
          if (b64.length <= 2400) return b64;
        }
      } catch (e) {}
      return '';
    };

    const readCharacterTitle = () => {
      try {
        const nodes = document.querySelectorAll('.risu-chat');
        for (let i = nodes.length - 1; i >= 0; i--) {
          const el = nodes[i];
          const nameEl = el.querySelector('span.text-lg, span.text-xl');
          const n = nameEl ? (nameEl.textContent || '').trim() : '';
          if (n && !el.querySelector('.justify-end')) return n;
        }
      } catch (e) {}
      return '';
    };

    const emitProgress = (force) => {
      if (!active) return;
      const spinner = findSpinner();
      const rawStage = stageOf(spinner);
      const latest = readNewestChat();
      const pm = readProviderManager();
      const isNewMsg = latest.idx > active.baseIdx || (latest.idx === active.baseIdx && latest.text !== active.baseText);
      const text = isNewMsg ? latest.text : '';
      const extras = rawStage === 4;

      const model = (pm && pm.model) || '';
      const toolName = (pm && pm.toolName) || '';
      const retryInfo = (pm && pm.retryInfo) || '';
      const countUnit = (pm && pm.countUnit) || 'chars';
      const speed = (pm && pm.speed) || null;
      const thoughtChars = (pm && pm.thoughtChars > 0)
        ? pm.thoughtChars
        : (isNewMsg && latest.thoughtLen > 0 ? latest.thoughtLen : active.lastThoughtChars);
      const chars = (pm && pm.phase === 'writing' && pm.pmChars > 0 && countUnit === 'tokens')
        ? pm.pmChars
        : Math.max(text.length, (pm && pm.phase === 'writing' ? pm.pmChars : 0));

      let phase = '';
      if (extras) phase = 'extras';
      else if (pm && pm.phase) phase = pm.phase;
      else if (text.length > 0) phase = 'writing';
      else if (isNewMsg && latest.hasThoughts) phase = 'thinking';
      else if (rawStage === 2) phase = 'memory';
      else if (rawStage === 1) phase = 'preparing';
      else if (rawStage === 3) phase = 'waiting';

      const thinking = phase === 'thinking';
      const stage = extras
        ? 4
        : ((chars > 0 || thinking || phase === 'tool' || phase === 'writing') && rawStage < 3 ? 3 : rawStage);

      const thoughtPreview = (isNewMsg && latest.thoughtText) ? latest.thoughtText.slice(-120) : '';
      const sig = [chars, stage, phase, thinking, extras, thoughtChars, thoughtPreview.slice(-32), countUnit, speed || 0, toolName, retryInfo, model].join('|');
      if (!force && sig === active.lastSig) return;
      active.lastSig = sig;
      active.lastThoughtChars = thoughtChars;
      active.lastCountUnit = countUnit;
      post({
        type: 'progress',
        jobId: active.jobId,
        chars,
        preview: text.slice(-TAIL),
        thinking,
        extras,
        stage,
        phase,
        model,
        thoughtChars,
        thoughtPreview,
        countUnit,
        speed,
        toolName,
        retryInfo,
      });
    };

    const finish = (cancelledByUpgrade) => {
      if (!active) return;
      const cur = active;
      active = null;
      if (cur.endTimer) clearTimeout(cur.endTimer);
      if (cur.pollTimer) clearInterval(cur.pollTimer);
      if (cancelledByUpgrade) {
        post({ type: 'end', jobId: cur.jobId, status: 'stopped', chars: 0, preview: '', thoughtChars: 0 });
      } else {
        const latest = readNewestChat();
        const isNewMsg = latest.idx > cur.baseIdx || (latest.idx === cur.baseIdx && latest.text !== cur.baseText);
        const text = isNewMsg ? latest.text : '';
        const thoughtChars = Math.max(cur.lastThoughtChars || 0, isNewMsg ? latest.thoughtLen : 0);
        const status = cur.aborted ? 'stopped' : (isNewMsg && latest.hasError ? 'failed' : 'done');
        post({ type: 'end', jobId: cur.jobId, status, chars: text.length, preview: text.slice(-TAIL), thoughtChars, countUnit: cur.lastCountUnit || 'chars' });
      }
      keepAlive.update();
    };

    const check = () => {
      if (pageAnnounces() || hasActiveModelJob()) {
        if (active) finish(true);
        return;
      }
      const spinner = findSpinner();
      const pm = readProviderManager();
      const pmActive = !!(pm && pm.phase);
      if (spinner || (active && pmActive)) {
        if (!active) {
          const base = readNewestChat();
          const stage = stageOf(spinner);
          active = {
            jobId: 'dom:' + (++seq),
            baseIdx: base.idx,
            baseText: base.text,
            lastSig: '',
            lastThoughtChars: 0,
            lastCountUnit: 'chars',
            aborted: false,
            endTimer: null,
            pollTimer: setInterval(() => { check(); emitProgress(false); }, 1000),
          };
          post({
            type: 'start',
            jobId: active.jobId,
            model: (pm && pm.model) || '',
            title: readCharacterTitle(),
            stage,
            avatar: readCharacterAvatar(),
          });
          keepAlive.update();
        } else {
          if (active.endTimer) { clearTimeout(active.endTimer); active.endTimer = null; }
          emitProgress(false);
        }
      } else if (active && !active.endTimer) {
        active.endTimer = setTimeout(() => finish(false), 1500);
      }
    };

    document.addEventListener('click', (event) => {
      if (!active) return;
      const btn = event.target && event.target.closest ? event.target.closest('button[aria-labelledby="cancel"]') : null;
      if (btn) active.aborted = true;
    }, true);

    const startObserving = () => {
      if (!document.body) return;
      let scheduled = false;
      const mo = new MutationObserver(() => {
        if (pageAnnounces() || scheduled) return;
        scheduled = true;
        setTimeout(() => { scheduled = false; check(); }, 150);
      });
      mo.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style'] });
    };
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', startObserving, { once: true });
    } else {
      startObserving();
    }

    return {
      isActive: () => active !== null,
      currentStage,
      yieldToModelJob: () => { if (active) finish(true); },
      stop: () => {
        if (active) active.aborted = true;
        const btn = document.querySelector('button[aria-labelledby="cancel"]');
        if (btn) btn.click();
      },
    };
  })();

  // ---- native → page commands (Stop, Reroll, chat deep-link, edge-swipe) ----
  window.__pocketRisuStopGeneration = (jobId) => {
    if (typeof jobId !== 'string' || !jobId) return;
    if (jobId.startsWith('chat:')) {
      window.dispatchEvent(new CustomEvent('pocketrisu:stop', { detail: { id: jobId.slice(5) } }));
    } else if (jobId.startsWith('dom:')) {
      domWatch.stop();
    } else {
      window.fetch('/api/model-jobs/' + encodeURIComponent(jobId), { method: 'DELETE' }).catch(() => {});
    }
  };
  window.__pocketRisuOpenChat = (jobId) => {
    if (typeof jobId !== 'string' || !jobId) return;
    if (jobId.startsWith('chat:')) {
      window.dispatchEvent(new CustomEvent('pocketrisu:open-chat', { detail: { id: jobId.slice(5) } }));
    }
  };
  window.__pocketRisuOpenChar = (chaId, chatId) => {
    if (typeof chaId !== 'string' || !chaId) return;
    window.dispatchEvent(new CustomEvent('pocketrisu:open-char', {
      detail: { chaId, chatId: typeof chatId === 'string' ? chatId : '' },
    }));
  };
  window.__pocketRisuRerollGeneration = (jobId) => {
    const raw = typeof jobId === 'string' ? jobId : '';
    const id = raw.startsWith('chat:') ? raw.slice(5) : raw;
    window.dispatchEvent(new CustomEvent('pocketrisu:reroll', { detail: { id, jobId: raw } }));
  };
  window.__pocketRisuEdgeSwipe = (direction) => {
    if (typeof direction !== 'string' || !direction) return;
    window.dispatchEvent(new CustomEvent('pocketrisu:edge-swipe', { detail: { direction } }));
  };

  // ---- downloads of in-page data (exported cards, presets, logs…) ----
  // WebView cannot download blob:/data: URLs itself. The file is read here and
  // handed to the app in pieces; the app saves it to Downloads.
  const readingBlobs = new Set();
  const deferredRevokes = new Set();
  const origRevokeObjectURL = URL.revokeObjectURL ? URL.revokeObjectURL.bind(URL) : null;
  if (origRevokeObjectURL) {
    URL.revokeObjectURL = function (url) {
      if (typeof url === 'string' && readingBlobs.has(url)) {
        deferredRevokes.add(url);
        return;
      }
      return origRevokeObjectURL(url);
    };
  }

  const sniffImageMime = (u8) => {
    if (!u8 || u8.length < 12) return '';
    if (u8[0] === 0x89 && u8[1] === 0x50 && u8[2] === 0x4E && u8[3] === 0x47) return 'image/png';
    if (u8[0] === 0xFF && u8[1] === 0xD8 && u8[2] === 0xFF) return 'image/jpeg';
    if (u8[0] === 0x47 && u8[1] === 0x49 && u8[2] === 0x46 && u8[3] === 0x38) return 'image/gif';
    if (u8[0] === 0x52 && u8[1] === 0x49 && u8[2] === 0x46 && u8[3] === 0x46 &&
        u8[8] === 0x57 && u8[9] === 0x45 && u8[10] === 0x42 && u8[11] === 0x50) return 'image/webp';
    return '';
  };

  const dataUrlToBlob = (href) => {
    const comma = href.indexOf(',');
    if (comma < 0) throw new Error('Invalid data URL');
    const meta = href.slice(5, comma);
    const body = href.slice(comma + 1);
    const isBase64 = /;base64$/i.test(meta);
    const mime = meta.replace(/;base64$/i, '').split(';')[0].trim() || 'application/octet-stream';
    if (isBase64) {
      const bin = atob(body.replace(/\s+/g, ''));
      const bytes = new Uint8Array(bin.length);
      for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      return new Blob([bytes], { type: mime });
    }
    return new Blob([decodeURIComponent(body)], { type: mime });
  };

  const pendingRelayAcks = new Map();
  window.addEventListener('message', (event) => {
    const d = event.data;
    if (d && d.__pocketRisuSaveBlobAck === true && typeof d.reqId === 'string') {
      const resolve = pendingRelayAcks.get(d.reqId);
      if (resolve) {
        pendingRelayAcks.delete(d.reqId);
        resolve(true);
      }
    }
  });

  const relayBlobToSubframes = (href, name) => {
    const frames = document.querySelectorAll('iframe');
    if (!frames.length) return Promise.resolve(false);
    const reqId = Date.now().toString(36) + Math.random().toString(36).slice(2);
    return new Promise((resolve) => {
      const timer = setTimeout(() => {
        pendingRelayAcks.delete(reqId);
        resolve(false);
      }, 1500);
      pendingRelayAcks.set(reqId, (ok) => {
        clearTimeout(timer);
        resolve(ok);
      });
      for (const f of frames) {
        try {
          f.contentWindow && f.contentWindow.postMessage({ __pocketRisuSaveBlob: true, href, name: name || '', reqId }, '*');
        } catch (e) {}
      }
    });
  };

  const saveInPage = async (href, name) => {
    const id = Date.now().toString(36) + Math.random().toString(36).slice(2);
    const isBlob = /^blob:/i.test(href || '');
    const isData = /^data:/i.test(href || '');
    if (isBlob) readingBlobs.add(href);
    let blob;
    try {
      if (isData) {
        try {
          const res = await origFetch(href);
          blob = res.ok ? await res.blob() : dataUrlToBlob(href);
        } catch (e) {
          blob = dataUrlToBlob(href);
        }
      } else {
        const res = await origFetch(href, { credentials: 'include' });
        if (!res.ok) throw new Error('HTTP ' + res.status);
        blob = await res.blob();
      }
    } catch (e) {
      if (isBlob) {
        const claimed = await relayBlobToSubframes(href, name);
        if (claimed) return;
      }
      post({ type: 'download-error', id, name: name || '', message: String(e && e.message || e) });
      return;
    } finally {
      if (isBlob) {
        readingBlobs.delete(href);
        if (deferredRevokes.delete(href) && origRevokeObjectURL) {
          try { origRevokeObjectURL(href); } catch (e) {}
        }
      }
    }
    try {
      let mime = blob.type || '';
      if (!mime || mime === 'application/octet-stream') {
        try {
          const head = new Uint8Array(await blob.slice(0, 16).arrayBuffer());
          const sniffed = sniffImageMime(head);
          if (sniffed) mime = sniffed;
        } catch (e) {}
      }
      post({ type: 'download-begin', id, name: name || '', mime, size: blob.size });
      const CHUNK = 256 * 1024;
      for (let off = 0; off < blob.size; off += CHUNK) {
        const bytes = new Uint8Array(await blob.slice(off, off + CHUNK).arrayBuffer());
        let bin = '';
        for (let i = 0; i < bytes.length; i += 0x8000) {
          bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
        }
        post({ type: 'download-chunk', id, data: btoa(bin) });
        if (off + CHUNK < blob.size) {
          await new Promise((r) => setTimeout(r, 4));
        }
      }
      post({ type: 'download-end', id });
    } catch (e) {
      post({ type: 'download-error', id, name: name || '', message: String(e && e.message || e) });
    }
  };
  // The app calls this for a blob:/data:/same-origin image URL (DownloadListener or long-press).
  window.__pocketRisuSaveBlob = (href, name) => { saveInPage(href, name); };
  window.__pocketRisuPollProgress = () => {
    try {
      if (pageAnnounces()) {
        window.dispatchEvent(new CustomEvent('pocketrisu:poll'));
      }
    } catch (e) {}
  };

  const inPageUrl = (href) => /^(blob|data):/i.test(href || '');
  const origClick = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function () {
    if (this.hasAttribute('download') && inPageUrl(this.href)) {
      saveInPage(this.href, this.getAttribute('download'));
      return;
    }
    return origClick.call(this);
  };
  document.addEventListener('click', (event) => {
    const a = event.target && event.target.closest ? event.target.closest('a[download]') : null;
    if (a && inPageUrl(a.href)) {
      event.preventDefault();
      saveInPage(a.href, a.getAttribute('download'));
    }
  }, true);
})();

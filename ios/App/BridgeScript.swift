import Foundation

/// Injected into the PocketRisu page at document start (main frame only).
///
/// The page announces every chat generation itself with `pocketrisu:generation`
/// events (src/ts/generationEvents.ts), whatever carries the request — model
/// preset, server job or plugin provider. This script forwards them to the app.
///
/// A page built before those events existed is watched through its calls to
/// the server's model-job API (`/api/model-jobs…`) instead:
///   start    — POST /api/model-jobs (kind main) answered with a job id,
///              or a running main job found in GET /api/model-jobs?active=1
///              (a generation picked up again after the page reloaded)
///   progress — text parsed out of a copy of the job's journal stream
///   end      — claim (done / failed), DELETE (stopped), or a terminal status
///
/// Nothing the page does is changed: responses are cloned, never consumed.
enum BridgeScript {
    static func source(strongKeepAlive: Bool, allowedOrigin: String) -> String {
        let escapedOrigin = allowedOrigin
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return """
        window.__pocketRisuStrongKeepAlive = \(strongKeepAlive ? "true" : "false");
        window.__pocketRisuAllowedOrigin = "\(escapedOrigin)";
        """ + "\n" + body
    }

    private static let body = #"""
(() => {
  if (window.__pocketRisuAllowedOrigin && location.origin !== window.__pocketRisuAllowedOrigin) return;
  if (window.__pocketRisuBridge) return;
  window.__pocketRisuBridge = true;
  // Ask the page for progress (it reads the answer from the chat).
  window.__pocketRisuNative = true;

  // Ensure edge-to-edge viewport-fit=cover so env(safe-area-inset-*) works
  // even against stock PocketRisu servers without a custom index.html.
  const ensureViewportCover = () => {
    try {
      let meta = document.querySelector('meta[name="viewport"]');
      if (!meta && document.head) {
        meta = document.createElement('meta');
        meta.name = 'viewport';
        meta.content = 'width=device-width, initial-scale=1.0, viewport-fit=cover';
        document.head.appendChild(meta);
      } else if (meta && !/viewport-fit\s*=\s*cover/i.test(meta.content || '')) {
        meta.content = (meta.content ? meta.content + ', ' : '') + 'viewport-fit=cover';
      }
    } catch (e) {}
  };
  if (document.head) ensureViewportCover();
  else document.addEventListener('DOMContentLoaded', ensureViewportCover, { once: true });

  const post = (msg) => {
    try { window.webkit.messageHandlers.pocketrisu.postMessage(msg); } catch (e) {}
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
  // Web Audio, not an <audio> element: a media element registers as
  // "Now Playing" and takes a second bubble in the Dynamic Island.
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
        // silence detection thresholds so background timers stay unthrottled.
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
    // Pre-unlock AudioContext inside the first real user gesture so iOS WebKit
    // allows resuming it later even if generation starts asynchronously or in background.
    const unlockOnGesture = () => {
      try {
        const AC = window.AudioContext || window.webkitAudioContext;
        if (!AC || ctx) return;
        ctx = new AC();
        ctx.addEventListener('statechange', () => {
          if (ctx && ctx.state !== 'running' && running() && window.__pocketRisuStrongKeepAlive) {
            ctx.resume().catch(() => {});
          }
        });
        ctx.resume().then(() => {
          if (!running() && ctx) ctx.suspend().catch(() => {});
        }).catch(() => {});
      } catch (e) {}
    };
    window.addEventListener('pointerdown', unlockOnGesture, { once: true, capture: true, passive: true });
    window.addEventListener('touchstart', unlockOnGesture, { once: true, capture: true, passive: true });
    return {
      isRunning: running,
      update() {
        if (!window.__pocketRisuStrongKeepAlive) return;
        try { running() ? start() : stop(); } catch (e) {}
      }
    };
  })();

  // ---- background rAF fallback while generating ----
  // PocketRisu coalesces streaming chunks through requestAnimationFrame, which
  // WebKit pauses while the app is backgrounded/locked. Without this shim,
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

  // ---- generations the page announces (Bridge v2) ----
  const announced = new Set();
  window.addEventListener('pocketrisu:generation', (event) => {
    const d = event.detail;
    if (!d || typeof d.id !== 'string') return;
    const jobId = 'chat:' + d.id;
    if (d.type === 'start') {
      announced.add(d.id);
      const msg = {
        type: 'start',
        jobId,
        model: d.model || '',
        title: d.title || '',
        stage: d.stage || 0,
      };
      if (typeof d.avatar === 'string' && d.avatar.length > 0) msg.avatar = d.avatar;
      post(msg);
    } else if (d.type === 'progress') {
      const msg = {
        type: 'progress',
        jobId,
        chars: d.chars || 0,
        preview: d.preview || '',
        thinking: !!d.thinking,
        extras: !!d.extras,
        stage: d.stage || 0,
      };
      if (typeof d.phase === 'string' && d.phase) msg.phase = d.phase;
      if (typeof d.model === 'string' && d.model) msg.model = d.model;
      if (typeof d.thoughtChars === 'number' && Number.isFinite(d.thoughtChars)) msg.thoughtChars = Math.max(0, Math.round(d.thoughtChars));
      if (typeof d.thoughtPreview === 'string' && d.thoughtPreview) {
        const tp = d.thoughtPreview.replace(/\s*\n\s*/g, ' ').trim();
        if (tp) msg.thoughtPreview = tp.length > 120 ? tp.slice(-120) : tp;
      }
      if (d.countUnit === 'tokens' || d.countUnit === 'chars') msg.countUnit = d.countUnit;
      if (typeof d.speed === 'number' && Number.isFinite(d.speed) && d.speed > 0) msg.speed = Math.round(d.speed);
      if (typeof d.toolName === 'string' && d.toolName) msg.toolName = d.toolName;
      if (typeof d.retryInfo === 'string' && d.retryInfo) msg.retryInfo = d.retryInfo;
      post(msg);
    } else if (d.type === 'end') {
      announced.delete(d.id);
      const msg = {
        type: 'end',
        jobId,
        status: d.status,
        chars: d.chars || 0,
        preview: d.preview || '',
      };
      if (typeof d.thoughtChars === 'number' && Number.isFinite(d.thoughtChars)) msg.thoughtChars = Math.max(0, Math.round(d.thoughtChars));
      if (d.countUnit === 'tokens' || d.countUnit === 'chars') msg.countUnit = d.countUnit;
      post(msg);
    }
    keepAlive.update();
  });

  // ---- recent chats snapshot (Bridge v2.1) ----
  window.addEventListener('pocketrisu:recent-chats', (event) => {
    try {
      const detail = event && event.detail;
      const rawItems = Array.isArray(detail) ? detail : (detail && Array.isArray(detail.items) ? detail.items : null);
      if (!rawItems) return;
      const items = [];
      for (const item of rawItems.slice(0, 12)) {
        if (!item || typeof item !== 'object') continue;
        const chaId = typeof item.chaId === 'string' ? item.chaId : '';
        const chatId = typeof item.chatId === 'string' ? item.chatId : '';
        const name = typeof item.name === 'string' ? item.name.slice(0, 80) : '';
        const chatName = typeof item.chatName === 'string' ? item.chatName.slice(0, 80) : '';
        const lastInteraction = (typeof item.lastInteraction === 'number' && Number.isFinite(item.lastInteraction))
          ? item.lastInteraction
          : 0;
        if (!chaId && !name) continue;
        items.push({ chaId, chatId, name, chatName, lastInteraction });
      }
      post({ type: 'recent-chats', items });
    } catch (e) {}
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
  const domWatch = (() => {
    let seq = 0;
    let active = null;

    const findSpinner = () => document.querySelector('button[aria-labelledby="cancel"] .loadmove');
    const stageOf = (el) => {
      if (!el || !el.className) return 0;
      const m = /chat-process-stage-([1-4])/.exec(String(el.className));
      return m ? Number(m[1]) : 0;
    };
    const currentStage = () => stageOf(findSpinner());

    const parseNumeric = (str) => {
      if (!str) return 0;
      const n = Number(String(str).replace(/,/g, ''));
      return Number.isFinite(n) ? Math.max(0, Math.round(n)) : 0;
    };

    const readProviderManagerFloating = () => {
      try {
        const outer = document.querySelector('.yumi-flotting-window');
        if (outer) {
          if (outer.style && outer.style.display === 'none') return null;
          const ocs = window.getComputedStyle ? window.getComputedStyle(outer) : null;
          if (ocs && (ocs.display === 'none' || ocs.visibility === 'hidden' || ocs.opacity === '0')) return null;
        }
        const el = document.querySelector('.yumi-flotting-window .pm-floating-window')
          || document.querySelector('.pm-floating-window')
          || outer
          || document.getElementById('yumi-flotting-window');
        if (!el) return null;
        if (el.style && el.style.display === 'none') return null;
        const cs = window.getComputedStyle ? window.getComputedStyle(el) : null;
        if (cs && (cs.display === 'none' || cs.visibility === 'hidden' || cs.opacity === '0')) return null;
        const primaryCard = el.firstElementChild || el;
        const raw = (primaryCard.innerText || primaryCard.textContent || '').trim();
        if (!raw) return null;

        let phase = '';
        let toolName = '';
        let retryInfo = '';
        let countUnit = '';
        let thoughtChars = 0;
        let outputChars = 0;
        let speed = null;
        let model = '';

        if (/도구\s*호출|함수\s*호출|tool\s*call/i.test(raw)) {
          phase = 'tool';
          const tm = /(?:도구\s*호출|도구|tool(?:\s*call)?)\s*[:：\-]?\s*([A-Za-z0-9_.\-/]{2,48})/i.exec(raw);
          if (tm && tm[1]) toolName = tm[1].trim();
        } else if (/재접속\s*중|재연결\s*중|재시도\s*중|재시도|reconnecting|retrying/i.test(raw)) {
          phase = 'reconnecting';
          const rm = /(\d+\s*\/\s*\d+)/.exec(raw);
          if (rm && rm[1]) retryInfo = rm[1].replace(/\s+/g, '');
        } else if (/추론\s*중|생각\s*중|thinking/i.test(raw)) {
          phase = 'thinking';
        } else if (/출력\s*중|응답\s*생성\s*중|생성\s*중|writing/i.test(raw)) {
          phase = 'writing';
        }

        const speedMatch = /(\d+(?:\.\d+)?)\s*(t\/s|tok\/s|tokens\/s|자\/초|c\/s|chars\/s)/i.exec(raw);
        if (speedMatch) {
          const v = Math.round(Number(speedMatch[1]));
          if (Number.isFinite(v) && v > 0) speed = v;
          if (/t\/s|tok\/s|tokens\/s/i.test(speedMatch[2])) countUnit = 'tokens';
          else countUnit = 'chars';
        }

        const thoughtMatch = /추론[^\d\n]{0,12}(\d[\d,]*)\s*(t|tok|tokens|토큰|자)?/i.exec(raw);
        if (thoughtMatch) {
          thoughtChars = parseNumeric(thoughtMatch[1]);
          if (thoughtMatch[2]) {
            countUnit = /자/.test(thoughtMatch[2]) ? 'chars' : 'tokens';
          }
        }
        const outMatch = /(?:출력|응답|본문)[^\d\n]{0,12}(\d[\d,]*)\s*(t|tok|tokens|토큰|자)?/i.exec(raw);
        if (outMatch) {
          outputChars = parseNumeric(outMatch[1]);
          if (outMatch[2] && !countUnit) {
            countUnit = /자/.test(outMatch[2]) ? 'chars' : 'tokens';
          }
        }
        if (thoughtChars === 0 && outputChars === 0) {
          const genericCount = /(\d[\d,]*)\s*(t\b|tok\b|tokens\b|토큰|자)/i.exec(raw);
          if (genericCount) {
            const val = parseNumeric(genericCount[1]);
            const u = /자/.test(genericCount[2]) ? 'chars' : 'tokens';
            if (!countUnit) countUnit = u;
            if (phase === 'thinking') thoughtChars = val;
            else if (phase === 'writing') outputChars = val;
          }
        }

        const modelEl = el.querySelector('[data-pm-model], .pm-model, .model-name');
        if (modelEl && modelEl.textContent) {
          model = modelEl.textContent.trim().slice(0, 48);
        } else {
          const mm = /(?:모델|model)\s*[:：]\s*([^\n·|]{2,48})/i.exec(raw);
          if (mm && mm[1]) model = mm[1].trim();
        }

        return { phase, toolName, retryInfo, countUnit: countUnit || 'chars', thoughtChars, outputChars, speed, model };
      } catch (e) {
        return null;
      }
    };

    const readNewestChat = () => {
      const nodes = document.querySelectorAll('.risu-chat');
      if (!nodes.length) return { idx: -1, text: '', name: '', hasThoughts: false, thoughtChars: 0, hasError: false };
      let best = nodes[nodes.length - 1];
      let bestIdx = -1;
      for (const el of nodes) {
        const rawIdx = el.getAttribute('data-chat-index');
        const idx = rawIdx !== null ? Number(rawIdx) : -1;
        if (!Number.isNaN(idx) && idx >= bestIdx) { bestIdx = idx; best = el; }
      }
      const hasError = !!best.querySelector('.risu-error, .x-risu-risu-error');
      const bodyEl = best.querySelector('.chattext') || best;
      const pmThoughtEl = bodyEl.querySelector('details[data-pm-thinking="v1"]');
      const anyThoughtEl = pmThoughtEl || bodyEl.querySelector('details');
      const hasThoughts = !!anyThoughtEl;
      let thoughtChars = 0;
      let thoughtPreview = '';
      if (anyThoughtEl) {
        try {
          const tc = anyThoughtEl.cloneNode(true);
          tc.querySelectorAll('summary, script, style, button').forEach((n) => n.remove());
          const thoughtText = (tc.textContent || '').replace(/\s+/g, ' ').trim();
          thoughtChars = thoughtText.length;
          if (thoughtText) thoughtPreview = thoughtText.slice(-120);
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
      return { idx: bestIdx, text, name, hasThoughts, thoughtChars, thoughtPreview, hasError };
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
      const pm = readProviderManagerFloating();
      const isNewMsg = latest.idx > active.baseIdx || (latest.idx === active.baseIdx && latest.text !== active.baseText);
      const text = isNewMsg ? latest.text : '';
      const extras = rawStage === 4;

      let phase = pm && pm.phase ? pm.phase : '';
      if (extras) phase = 'extras';
      const thinking = phase === 'thinking' || (!phase && isNewMsg && latest.hasThoughts && text.length === 0);
      const thoughtChars = Math.max(pm ? pm.thoughtChars : 0, isNewMsg ? latest.thoughtChars : 0);
      const thoughtPreview = (thinking && isNewMsg && latest.thoughtPreview) ? latest.thoughtPreview : '';
      const countUnit = pm && pm.countUnit ? pm.countUnit : 'chars';
      const chars = (pm && pm.countUnit === 'tokens' && pm.outputChars > 0) ? pm.outputChars : text.length;
      const speed = pm && pm.speed ? pm.speed : null;
      const toolName = pm ? pm.toolName : '';
      const retryInfo = pm ? pm.retryInfo : '';
      const model = pm ? pm.model : '';
      const stage = extras ? 4 : ((chars > 0 || thinking || phase === 'tool' || phase === 'writing') && rawStage < 3 ? 3 : rawStage);

      const sig = `${chars}|${stage}|${thinking}|${phase}|${thoughtChars}|${thoughtPreview}|${countUnit}|${speed || ''}|${toolName}|${retryInfo}|${model}`;
      if (!force && sig === active.lastSig) return;
      active.lastSig = sig;
      active.lastThoughtChars = thoughtChars;
      active.lastCountUnit = countUnit;

      const msg = {
        type: 'progress',
        jobId: active.jobId,
        chars,
        preview: text.slice(-TAIL),
        thinking,
        extras,
        stage,
        thoughtChars,
        countUnit,
      };
      if (thoughtPreview) msg.thoughtPreview = thoughtPreview;
      if (phase) msg.phase = phase;
      if (speed !== null) msg.speed = speed;
      if (toolName) msg.toolName = toolName;
      if (retryInfo) msg.retryInfo = retryInfo;
      if (model) msg.model = model;
      post(msg);
    };

    const finish = (cancelledByUpgrade) => {
      if (!active) return;
      const cur = active;
      active = null;
      if (cur.endTimer) clearTimeout(cur.endTimer);
      if (cur.pollTimer) clearInterval(cur.pollTimer);
      if (cancelledByUpgrade) {
        post({ type: 'end', jobId: cur.jobId, status: 'stopped', chars: 0, preview: '' });
      } else {
        const latest = readNewestChat();
        const isNewMsg = latest.idx > cur.baseIdx || (latest.idx === cur.baseIdx && latest.text !== cur.baseText);
        const text = isNewMsg ? latest.text : '';
        const status = cur.aborted ? 'stopped' : (isNewMsg && latest.hasError ? 'failed' : 'done');
        post({
          type: 'end',
          jobId: cur.jobId,
          status,
          chars: text.length,
          preview: text.slice(-TAIL),
          thoughtChars: Math.max(cur.lastThoughtChars || 0, isNewMsg ? latest.thoughtChars : 0),
          countUnit: cur.lastCountUnit || 'chars',
        });
      }
      keepAlive.update();
    };

    const check = () => {
      if (pageAnnounces() || hasActiveModelJob()) {
        if (active) finish(true);
        return;
      }
      const spinner = findSpinner();
      if (spinner) {
        if (!active) {
          const base = readNewestChat();
          const pm = readProviderManagerFloating();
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
          const startMsg = {
            type: 'start',
            jobId: active.jobId,
            model: (pm && pm.model) || '',
            title: readCharacterTitle(),
            stage,
          };
          const avatar = readCharacterAvatar();
          if (avatar) startMsg.avatar = avatar;
          post(startMsg);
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
      mo.observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
    };
    if (document.readyState === 'loading') {
      document.addEventListener('DOMContentLoaded', startObserving, { once: true });
    } else {
      startObserving();
    }

    return {
      isActive: () => active !== null,
      currentStage,
      pollNow: () => { check(); if (active) emitProgress(false); },
      yieldToModelJob: () => { if (active) finish(true); },
      stop: () => {
        if (active) active.aborted = true;
        const btn = document.querySelector('button[aria-labelledby="cancel"]');
        if (btn) btn.click();
      },
    };
  })();

  // ---- long-press image detection (~500ms stationary touch on <img>) ----
  (() => {
    const HOLD_MS = 500;
    const MOVE_LIMIT_PX = 10;
    let timer = null;
    let startX = 0;
    let startY = 0;
    let targetImg = null;
    let suppressClickUntil = 0;

    const cancel = () => {
      if (timer) { clearTimeout(timer); timer = null; }
      targetImg = null;
    };

    const blobToDataUrl = (img, src) => {
      return new Promise((resolve) => {
        const fallbackCanvas = () => {
          try {
            const w = img.naturalWidth || img.width;
            const h = img.naturalHeight || img.height;
            if (!w || !h) { resolve(''); return; }
            const canvas = document.createElement('canvas');
            canvas.width = w;
            canvas.height = h;
            const ctx = canvas.getContext('2d');
            if (!ctx) { resolve(''); return; }
            ctx.drawImage(img, 0, 0, w, h);
            resolve(canvas.toDataURL('image/png'));
          } catch (e) {
            resolve('');
          }
        };
        try {
          origFetch(src).then((res) => {
            if (!res.ok) throw new Error('blob fetch failed');
            return res.blob();
          }).then((blob) => {
            const reader = new FileReader();
            reader.onloadend = () => {
              if (typeof reader.result === 'string' && reader.result.startsWith('data:')) {
                resolve(reader.result);
              } else {
                fallbackCanvas();
              }
            };
            reader.onerror = fallbackCanvas;
            reader.readAsDataURL(blob);
          }).catch(fallbackCanvas);
        } catch (e) {
          fallbackCanvas();
        }
      });
    };

    const emitImageAction = async (img) => {
      try {
        const rawSrc = (img.currentSrc || img.getAttribute('src') || img.src || '').trim();
        if (!rawSrc) return;
        const alt = (img.alt || img.getAttribute('title') || '').trim().slice(0, 120);
        if (rawSrc.startsWith('blob:')) {
          const dataUrl = await blobToDataUrl(img, rawSrc);
          if (!dataUrl) return;
          post({ type: 'image-action', src: dataUrl, alt });
          return;
        }
        if (rawSrc.startsWith('data:')) {
          post({ type: 'image-action', src: rawSrc, alt });
          return;
        }
        let resolved = rawSrc;
        try { resolved = new URL(rawSrc, location.href).href; } catch (e) {}
        post({ type: 'image-action', src: resolved, alt });
      } catch (e) {}
    };

    document.addEventListener('touchstart', (event) => {
      cancel();
      if (!event.touches || event.touches.length !== 1) return;
      const el = event.target && event.target.closest ? event.target.closest('img') : null;
      if (!el) return;
      if (el.closest && el.closest('.rs-sidebar, .sidebar-avatar, .sidebar-touch-target')) return;
      const rawSrc = (el.currentSrc || el.getAttribute('src') || el.src || '').trim();
      if (!rawSrc) return;
      const rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
      if (rect && rect.width < 24 && rect.height < 24) return;
      const touch = event.touches[0];
      startX = touch.clientX;
      startY = touch.clientY;
      targetImg = el;
      timer = setTimeout(() => {
        const img = targetImg;
        cancel();
        if (!img || !img.isConnected) return;
        suppressClickUntil = Date.now() + 600;
        emitImageAction(img);
      }, HOLD_MS);
    }, { capture: true, passive: true });

    document.addEventListener('touchmove', (event) => {
      if (!timer) return;
      if (!event.touches || event.touches.length !== 1) { cancel(); return; }
      const t = event.touches[0];
      if (Math.hypot(t.clientX - startX, t.clientY - startY) > MOVE_LIMIT_PX) cancel();
    }, { capture: true, passive: true });

    document.addEventListener('touchend', cancel, { capture: true, passive: true });
    document.addEventListener('touchcancel', cancel, { capture: true, passive: true });
    window.addEventListener('scroll', cancel, { capture: true, passive: true });
    document.addEventListener('click', (event) => {
      if (Date.now() < suppressClickUntil) {
        event.preventDefault();
        event.stopPropagation();
      }
    }, true);
  })();

  // ---- native → page commands (Live Activity actions, deep-link, edge swipe) ----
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
    const safeChaId = typeof chaId === 'string' ? chaId : '';
    const safeChatId = typeof chatId === 'string' ? chatId : '';
    if (!safeChaId && !safeChatId) return;
    window.dispatchEvent(new CustomEvent('pocketrisu:open-char', { detail: { chaId: safeChaId, chatId: safeChatId } }));
  };
  window.__pocketRisuRerollGeneration = (jobId) => {
    if (typeof jobId !== 'string' || !jobId) return;
    const id = jobId.startsWith('chat:') ? jobId.slice(5) : jobId;
    window.dispatchEvent(new CustomEvent('pocketrisu:reroll', { detail: { id, jobId } }));
  };
  window.__pocketRisuEdgeSwipe = (direction) => {
    if (direction !== 'left' && direction !== 'right') return;
    window.dispatchEvent(new CustomEvent('pocketrisu:edge-swipe', { detail: { direction } }));
  };
  window.__pocketRisuPollProgress = () => {
    try {
      if (pageAnnounces()) {
        window.dispatchEvent(new CustomEvent('pocketrisu:poll'));
      } else {
        domWatch.pollNow();
      }
      keepAlive.update();
    } catch (e) {}
  };
})();
"""#
}

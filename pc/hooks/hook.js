#!/usr/bin/env node
// Agent Island — Claude Code hook.
//
// Turns a Claude Code hook event (JSON on stdin) into a tiny status update
// { sid, ev, project, detail, prompt, ts }, encrypts it on this machine, and
// hands it to a detached sender so Claude Code is never blocked.
//
// Best-effort by design: any problem (not paired, offline, bad input) => exit 0.
'use strict';

const path = require('path');
const { spawn } = require('child_process');
const core = require('../lib/core');

// --- detached sender mode: node hook.js --send <ciphertext> ---
if (process.argv[2] === '--send') {
  const cfg = core.loadConfig();
  if (cfg) core.publish(cfg, process.argv[3]).catch(() => {}).finally(() => process.exit(0));
  else process.exit(0);
  return;
}

const hookEvent = process.argv[2] || '';

function readStdin() {
  try {
    return JSON.parse(require('fs').readFileSync(0, 'utf8') || '{}');
  } catch {
    return {};
  }
}

function clip(s, n) {
  s = String(s || '').replace(/\s+/g, ' ').trim();
  return s.length > n ? s.slice(0, n - 1) + '…' : s;
}

function baseName(p) {
  return String(p || '').replace(/[\\/]+$/, '').split(/[\\/]/).pop() || '';
}

function toolDetail(name, input) {
  input = input && typeof input === 'object' ? input : {};
  if (input.command) return `${name}: ${clip(input.command, 48)}`;
  if (input.file_path) return `${name} ${baseName(input.file_path)}`;
  if (input.pattern) return `${name} ${clip(input.pattern, 40)}`;
  if (input.description) return `${name}: ${clip(input.description, 48)}`;
  return clip(name, 48);
}

function main() {
  const cfg = core.loadConfig();
  if (!cfg) return; // not paired yet

  const input = readStdin();
  const sid = String(input.session_id || 'unknown');
  const project = clip(baseName(input.cwd) || 'Claude Code', 40);
  const now = Date.now();

  let ev = null;
  let detail = '';
  let prompt;
  let essential = true;

  switch (hookEvent) {
    case 'UserPromptSubmit':
      ev = 'working';
      detail = 'Thinking…';
      if (cfg.promptPreview) prompt = clip(input.prompt, 30);
      break;
    case 'PreToolUse':
      if (!cfg.toolDetail) return;
      ev = 'tool';
      detail = toolDetail(input.tool_name || 'Tool', input.tool_input);
      essential = false;
      break;
    case 'PermissionRequest':
      ev = 'attention';
      detail = `Allow ${input.tool_name || 'tool'}?`;
      break;
    case 'Notification': {
      const msg = String(input.message || '');
      // The "waiting for your input" idle ping fires after Stop — already shown as done.
      if (/waiting for your input/i.test(msg)) return;
      ev = 'attention';
      detail = clip(msg || 'Needs your attention', 60);
      break;
    }
    case 'Stop':
      ev = 'done';
      detail = 'Done';
      break;
    case 'SessionEnd':
      ev = 'end';
      break;
    default:
      return;
  }

  // Throttling / dedupe, to stay well inside ntfy.sh's free daily quota.
  const state = core.loadState();
  const today = new Date().toISOString().slice(0, 10);
  if (state.day !== today) {
    state.day = today;
    state.count = 0;
  }
  state.sessions = state.sessions || {};
  const s = (state.sessions[sid] = state.sessions[sid] || {});

  if (ev === 'tool') {
    if (state.count >= cfg.dailySoftLimit) return;
    if (s.lastTool && now - s.lastTool < cfg.toolThrottleSeconds * 1000) return;
    if (s.lastEv === 'done' || s.lastEv === 'end') return; // stray tool event after finishing
    s.lastTool = now;
  } else if (ev === 'attention' && s.lastEv === 'attention' && now - (s.lastAt || 0) < 15000) {
    return; // PermissionRequest + Notification for the same prompt
  }
  if (ev === 'working') s.lastTool = now; // the "working" message covers the first minute

  s.lastEv = ev === 'tool' ? 'working' : ev;
  s.lastAt = now;
  state.count = (state.count || 0) + 1;
  if (ev === 'end') delete state.sessions[sid];
  // forget sessions idle for > 1 day
  for (const [k, v] of Object.entries(state.sessions)) if (now - (v.lastAt || 0) > 864e5) delete state.sessions[k];
  core.saveState(state);

  const payload = { v: 1, sid, ev, project, detail, ts: now };
  if (prompt !== undefined) payload.prompt = prompt;
  if (!essential) payload.minor = true;

  const body = core.encrypt(cfg, payload);
  const child = spawn(process.execPath, [__filename, '--send', body], {
    detached: true,
    stdio: 'ignore',
    windowsHide: true,
  });
  child.unref();
}

try {
  main();
} catch {}

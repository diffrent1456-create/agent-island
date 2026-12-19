// Agent Island — shared helpers for the Claude Code hook and the pairing script.
// No dependencies: Node 18+ (built-in fetch + crypto).
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const crypto = require('crypto');

const CONFIG_DIR = path.join(os.homedir(), '.agent-island');
const CONFIG_PATH = path.join(CONFIG_DIR, 'config.json');
const STATE_PATH = path.join(os.tmpdir(), 'agent-island-state.json');

const DEFAULTS = {
  server: 'https://ntfy.sh',
  topic: '',
  key: '', // base64url, 32 bytes (AES-256-GCM)
  promptPreview: true, // send first 30 chars of each prompt (encrypted)
  toolDetail: true, // send "what tool is running" updates
  toolThrottleSeconds: 60, // at most one tool update per session per N seconds
  dailySoftLimit: 200, // ntfy.sh allows ~250 msgs/day; past this, only essential events go out
};

function loadConfig() {
  try {
    const cfg = { ...DEFAULTS, ...JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8')) };
    if (!cfg.topic || !cfg.key) return null;
    cfg.server = cfg.server.replace(/\/+$/, '');
    return cfg;
  } catch {
    return null;
  }
}

function saveConfig(cfg) {
  fs.mkdirSync(CONFIG_DIR, { recursive: true });
  fs.writeFileSync(CONFIG_PATH, JSON.stringify(cfg, null, 2));
}

function newPairing(server = DEFAULTS.server) {
  // Topic acts as an unguessable channel name; key encrypts everything sent on it.
  const topic = 'ai-' + crypto.randomBytes(18).toString('base64url').replace(/[-_]/g, 'x');
  const key = crypto.randomBytes(32).toString('base64url');
  return { ...DEFAULTS, server, topic, key };
}

function pairingLink(cfg) {
  const q = new URLSearchParams({ s: cfg.server, t: cfg.topic, k: cfg.key });
  return `agentisland://pair?${q.toString()}`;
}

// AES-256-GCM; output = base64(iv[12] | ciphertext | tag[16]) — the same layout
// as CryptoKit's AES.GCM.SealedBox(combined:) on the iPhone.
function encrypt(cfg, obj) {
  const key = Buffer.from(cfg.key, 'base64url');
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', key, iv);
  const ct = Buffer.concat([c.update(JSON.stringify(obj), 'utf8'), c.final()]);
  return Buffer.concat([iv, ct, c.getAuthTag()]).toString('base64');
}

async function publish(cfg, body, timeoutMs = 8000) {
  const res = await fetch(`${cfg.server}/${cfg.topic}`, {
    method: 'POST',
    body,
    headers: { 'Content-Type': 'text/plain' },
    signal: AbortSignal.timeout(timeoutMs),
  });
  return res.status;
}

function loadState() {
  try {
    return JSON.parse(fs.readFileSync(STATE_PATH, 'utf8'));
  } catch {
    return {};
  }
}

function saveState(state) {
  try {
    fs.writeFileSync(STATE_PATH, JSON.stringify(state));
  } catch {}
}

module.exports = {
  CONFIG_PATH,
  DEFAULTS,
  loadConfig,
  saveConfig,
  newPairing,
  pairingLink,
  encrypt,
  publish,
  loadState,
  saveState,
};

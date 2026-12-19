#!/usr/bin/env node
// Agent Island — pairing & test tool.
//
//   node pair.js            create a pairing (once) and print the pairing link
//   node pair.js --new      throw away the old pairing and make a new one
//   node pair.js --test     send a fake "working → done" sequence to the phone
//   node pair.js --link     print only the pairing link (for QR tools)
'use strict';

const core = require('./lib/core');

async function main() {
  const args = process.argv.slice(2);
  let cfg = core.loadConfig();

  if (args.includes('--new') || !cfg) {
    cfg = core.newPairing(cfg ? cfg.server : undefined);
    core.saveConfig(cfg);
    console.log(`New pairing saved to ${core.CONFIG_PATH}`);
  }

  if (args.includes('--link')) {
    process.stdout.write(core.pairingLink(cfg));
    return;
  }

  if (args.includes('--test')) {
    const sid = 'test-' + Date.now();
    const send = async (ev, detail, extra = {}) => {
      const status = await core.publish(
        cfg,
        core.encrypt(cfg, { v: 1, sid, ev, project: 'agent-island-test', detail, ts: Date.now(), ...extra }),
      );
      console.log(`${ev.padEnd(9)} -> HTTP ${status}`);
    };
    await send('working', 'Thinking…', { prompt: 'Test from your PC' });
    await new Promise((r) => setTimeout(r, 6000));
    await send('tool', 'Bash: npm test');
    await new Promise((r) => setTimeout(r, 6000));
    await send('done', 'Done');
    await new Promise((r) => setTimeout(r, 4000));
    await send('end', '');
    return;
  }

  console.log('\nOpen this link on your iPhone (or scan its QR code) to pair the Agent Island app:\n');
  console.log('  ' + core.pairingLink(cfg) + '\n');
  console.log('Keep it private: anyone with this link can read your Claude Code status updates.');
}

main().catch((e) => {
  console.error(e.message);
  process.exit(1);
});

'use strict';

const { execFileSync } = require('node:child_process');

function hammerspoonJson(hs, code) {
  const prefix = 'NATSUME_TEST_JSON:';
  const output = execFileSync(hs, [
    '-c',
    `local json = (function() ${code} end)(); return "${prefix}" .. json`,
  ], { encoding: 'utf8', timeout: 6000 });
  const replies = output.split(/\r?\n/).filter(line => line.startsWith(prefix));
  if (replies.length !== 1) throw Error(`Expected one Hammerspoon JSON reply, got ${replies.length}`);
  return JSON.parse(replies[0].slice(prefix.length));
}

module.exports = hammerspoonJson;

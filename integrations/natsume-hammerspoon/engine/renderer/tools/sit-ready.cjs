'use strict';

const assert = require('node:assert/strict');

function readSitReady(message, scale, requireSeat) {
  const { reachDown, seat } = message;
  assert.ok(Number.isFinite(reachDown) && reachDown >= 0, 'sit ready must report reachDown');
  if (requireSeat) {
    assert.ok(Number.isFinite(seat?.bottom), 'sit ready must report seat.bottom');
  }
  return { extension: Math.ceil(reachDown * scale), seat };
}

module.exports = readSitReady;

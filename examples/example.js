// Example: node examples/example.js <TOKEN> [host] [port]
// (or set the VINPUT_TOKEN environment variable).
'use strict';

const path = require('path');
const { GameSimulation } = require(path.join(__dirname, '..', 'lib', 'game_simulation.js'));

const token = process.argv[2] || process.env.VINPUT_TOKEN || '';
const host = process.argv[3] || '127.0.0.1';
const port = Number(process.argv[4] || 28700);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

(async () => {
  const g = new GameSimulation(host, port, 'example-js', token, {
    onError: (msg) => console.error('[error]', msg),
  });
  console.log('Focus the target window - starting in 3 s...');
  await sleep(3000);

  // W and S are held at the same time: S is released after 0.5 s, W after 1 s
  g.tap('W', 1000);
  await sleep(10);
  g.tap('S', 500);

  g.move(100, 0);             // mouse 100 px to the right
  g.wheel(-120);              // wheel one notch down
  g.combo(['LSHIFT', 'A'], 30);

  try {
    const waited = await g.sync(); // the only call that waits for the server
    console.log(`server executed everything, sync took ${waited} ms`);
  } catch (e) {
    console.error(e.message);
  }
  await sleep(1100);          // keep the connection until the taps end (disconnecting releases keys)
  await g.close();
})();

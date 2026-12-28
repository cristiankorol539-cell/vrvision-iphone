// Plays the friend: opens your link in Chrome with a pretended camera, calls, and looks at what arrives.
// node Tests/call.mjs <link> <picture.png>
import { spawn } from 'node:child_process';
import { writeFileSync, rmSync, openSync, readFileSync } from 'node:fs';

const [link, picture] = process.argv.slice(2), sleep = (ms) => new Promise((r) => setTimeout(r, ms));
rmSync('/tmp/vrvision-friend', { recursive: true, force: true });
const chrome = spawn(process.env.CHROME ?? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', [
  '--headless=new', '--remote-debugging-port=9333', '--user-data-dir=/tmp/vrvision-friend', '--window-size=700,900', '--no-first-run',
  '--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required',
  '--disable-features=WebRtcHideLocalIpsWithMdns', '--use-mock-keychain', '--password-store=basic', '--no-default-browser-check', '--disable-gpu', '--mute-audio', link,
], { stdio: ['ignore', 'ignore', openSync('/tmp/vrvision-friend.log', 'w')] });
process.on('exit', () => chrome.kill());
chrome.on('exit', (code, signal) => console.log(`FRIEND: Chrome has ended, ${code} ${signal}`));
setTimeout(() => {
  console.log(`FRIEND: took too long\n${readFileSync('/tmp/vrvision-friend.log', 'utf8').slice(0, 3000)}`);
  process.exit(1);
}, 170000);

let page;
while (!page) {
  await sleep(1000);
  page = await fetch('http://127.0.0.1:9333/json', { signal: AbortSignal.timeout(5000) }).then((r) => r.json()).then((all) => all.find((p) => p.type === 'page' && p.url.startsWith('http')), () => null);
}
console.log('FRIEND: Chrome is open');
const socket = new WebSocket(page.webSocketDebuggerUrl), waits = new Map();
let number = 0;
await new Promise((r) => { socket.onopen = r; });
socket.onmessage = (e) => { const m = JSON.parse(e.data); waits.get(m.id)?.(m.result); waits.delete(m.id); };
const ask = (method, params = {}) => new Promise((r) => { waits.set(++number, r); socket.send(JSON.stringify({ id: number, method, params })); });
const run = async (expression) => (await ask('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })).result?.value;
async function until(what, expression, seconds) {
  const from = Date.now();
  while (Date.now() - from < seconds * 1000) {
    if (await run(expression)) { console.log(`FRIEND: ${what} after ${((Date.now() - from) / 1000).toFixed(1)} s`); return true; }
    await sleep(300);
  }
  console.log(`FRIEND: ${what}: NO. State: ${await run("document.getElementById('state').textContent")}`);
  return false;
}
const state = "document.getElementById('state').textContent";
let ok = await until('meets the app', `${state} === 'В сети'`, 60);
await run("document.getElementById('write').value = 'Привет из браузера 👋'; document.getElementById('form').requestSubmit()");
ok = await until('the message arrived', "document.querySelector('#log .mine:not(.wait)') !== null", 10) && ok;
await run("document.getElementById('call').click()");
ok = await until('the app answers', `${state} === 'Идёт звонок'`, 25) && ok;
ok = await until('sees the room', "Number(document.getElementById('view').dataset.frames ?? 0) > 30", 30) && ok;
const before = await run("Number(document.getElementById('view').dataset.frames ?? 0)");
await sleep(8000);
const after = await run("Number(document.getElementById('view').dataset.frames ?? 0)");
console.log(`FRIEND: ${((after - before) / 8).toFixed(1)} pictures a second, ${await run("document.getElementById('view').width + 'x' + document.getElementById('view').height")}`);
const shot = await ask('Page.captureScreenshot', { format: 'png' });
if (shot?.data) writeFileSync(picture, Buffer.from(shot.data, 'base64'));
console.log(ok ? 'FRIEND: CALL OK' : 'FRIEND: CALL FAILED');
await sleep(12000); // the app's own picture is taken meanwhile
process.exit(ok ? 0 : 1);
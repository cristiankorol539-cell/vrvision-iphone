// A pretended Lumix G85: answers cam.cgi and sends its live pictures over UDP, as the real one does.
// node Tests/lumix.mjs <port> [picture.jpg ...]
import { createServer } from 'node:http';
import { createSocket } from 'node:dgram';
import { readFileSync } from 'node:fs';

const [port, ...files] = process.argv.slice(2);
const pictures = files.length ? files.map((f) => readFileSync(f)) : [0, 1, 2].map((n) => Buffer.concat([Buffer.from([0xff, 0xd8]), Buffer.alloc(3000, n), Buffer.from([0xff, 0xd9])]));
const udp = createSocket('udp4');
let asked = 0, filming = false, timer, sent = 0;

function packet(jpeg) { // the head: its length minus 32 stands in bytes 30 and 31
  const more = 100 + sent % 40, head = Buffer.alloc(32 + more);
  head.writeUInt16BE(more, 30);
  return Buffer.concat([head, jpeg]);
}
const xml = (inside) => `<?xml version="1.0" encoding="UTF-8"?>\r\n<camrply>${inside}</camrply>`;

createServer((ask, reply) => {
  const q = new URL(ask.url, 'http://camera').searchParams, mode = q.get('mode'), value = q.get('value');
  let text = xml('<result>ok</result>');
  if (mode === 'accctrl') text = ++asked === 1 ? 'ok_under_research_no_msg,G85,remote' : 'ok,G85,remote,encrypted';
  else if (mode === 'getstate') text = xml(`<result>ok</result><state><batt>2/3</batt><cammode>rec</cammode><video_remaincapacity>4260</video_remaincapacity><rec>${filming ? 'on' : 'off'}</rec></state>`);
  else if (mode === 'startstream') {
    clearInterval(timer);
    const host = ask.socket.remoteAddress.replace('::ffff:', '');
    timer = setInterval(() => udp.send(packet(pictures[Math.floor(sent++ / 15) % pictures.length]), Number(value), host, () => {}), 33);
  } else if (mode === 'stopstream') clearInterval(timer);
  else if (value === 'video_recstart') filming = true;
  else if (value === 'video_recstop') filming = false;
  else if (value === 'capture' && filming) text = xml('<result>err_busy</result>');
  console.log(`LUMIX ${ask.url}`);
  reply.writeHead(200, { 'content-type': 'text/xml', 'content-length': Buffer.byteLength(text) }).end(text);
}).listen(Number(port), '127.0.0.1', () => console.log('LUMIX ready'));

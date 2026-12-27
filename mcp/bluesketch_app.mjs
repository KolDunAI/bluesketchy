// MCP-сервер (stdio) для Claude Code: управляет открытым окном BlueSketch.
//   node mcp/bluesketch_app.mjs                         — сервер MCP
//   node mcp/bluesketch_app.mjs call <инструмент> [json|@файл] [папка] — один вызов, картинки в папку
// Адрес и ключ приложение кладёт в ~/.bluesketch/control-<pid>.json, пока запущено.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import readline from 'node:readline';

const dir = process.env.BLUESKETCH_CONTROL_DIR ?? path.join(os.homedir(), '.bluesketch');
const VERSIONS = ['2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05'];
const OFF = 'BlueSketch не запущен или управление выключено: откройте приложение на этом ПК и повторите.';

// Открытые окна, новые первыми. Файл мог остаться от упавшего приложения.
function windows() {
  let names = [];
  try {
    names = fs.readdirSync(dir).filter((n) => /^control-\d+\.json$/.test(n));
  } catch {}
  const list = [];
  for (const n of names) {
    try {
      const f = path.join(dir, n);
      const c = JSON.parse(fs.readFileSync(f, 'utf8'));
      if (/^http:\/\/127\.0\.0\.1:\d+\/mcp$/.test(c.url)) list.push({ ...c, at: fs.statSync(f).mtimeMs });
    } catch {}
  }
  return list.sort((a, b) => b.at - a.at);
}

// Выбранное окно держим до конца сеанса: правки не должны перескочить в другое.
let current = null;
async function post(msg) {
  const list = windows();
  const same = list.find((w) => w.url === current?.url);
  for (const c of same ? [same] : list) {
    const r = await postTo(c, msg);
    if (r !== undefined) {
      current = c;
      return r;
    }
  }
  current = null;
  throw Error(OFF);
}

// undefined — в этом окне никто не отвечает.
async function postTo(c, msg) {
  let r;
  try {
    r = await fetch(c.url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', Authorization: 'Bearer ' + c.token },
      body: JSON.stringify(msg),
    });
  } catch (e) {
    if (e.cause?.code === 'ECONNREFUSED') return undefined;
    throw Error('Связь с BlueSketch прервалась: ' + (e.cause?.message ?? e.message));
  }
  if (r.status === 202) return null;
  if (!r.ok) throw Error('BlueSketch ответил ' + r.status);
  return r.json();
}

// Приложение может стартовать позже Claude Code: сервер отвечает и без него,
// а список инструментов обновляется, когда окно появилось.
let known = null;
const send = (m) => process.stdout.write(JSON.stringify(m) + '\n');
const launch = {
  name: 'app_status',
  description: 'Запущен ли BlueSketch и доступно ли управление. Остальные инструменты появляются, когда приложение открыто.',
  inputSchema: { type: 'object', properties: {} },
};

async function handle(m) {
  const { id, method } = m;
  if (id == null) return;
  const ok = (result) => send({ jsonrpc: '2.0', id, result });
  try {
    if (method === 'initialize') {
      const v = m.params?.protocolVersion;
      let instructions = 'Управляет моделью, открытой в окне BlueSketch. Перед работой вызовите app_status, затем guide.';
      try {
        instructions = (await post(m))?.result?.instructions ?? instructions;
      } catch {}
      return ok({
        protocolVersion: VERSIONS.includes(v) ? v : VERSIONS[1],
        capabilities: { tools: { listChanged: true } },
        serverInfo: { name: 'bluesketch-app', version: '1.0.0' },
        instructions,
      });
    }
    if (method === 'ping') return ok({});
    if (method === 'tools/list') {
      try {
        known = (await post(m)).result.tools;
      } catch {}
      return ok({ tools: [launch, ...(known ?? [])] });
    }
    if (method === 'tools/call' && m.params?.name === 'app_status') {
      const r = await post({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'list_projects', arguments: {} } });
      if (!known) send({ jsonrpc: '2.0', method: 'notifications/tools/list_changed' });
      return ok(r.result);
    }
    const r = await post(m);
    return send(r ?? { jsonrpc: '2.0', id, result: {} });
  } catch (e) {
    if (method === 'tools/call') return ok({ content: [{ type: 'text', text: e.message }], isError: true });
    send({ jsonrpc: '2.0', id, error: { code: -32603, message: e.message } });
  }
}

const [cmd, name, arg, out] = process.argv.slice(2);
if (cmd === 'call') {
  try {
    const text = arg?.startsWith('@') ? fs.readFileSync(arg.slice(1), 'utf8') : arg;
    const r = await post({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name, arguments: text ? JSON.parse(text) : {} } });
    if (r.error) throw Error(r.error.message);
    let n = 0;
    for (const c of r.result.content) {
      if (c.type === 'text') console.log(c.text);
      else if (out) {
        const f = path.join(out, `${name}_${n++}.png`);
        fs.writeFileSync(f, Buffer.from(c.data, 'base64'));
        console.log(f);
      }
    }
    process.exitCode = r.result.isError ? 1 : 0;
  } catch (e) {
    console.error(e.message);
    process.exitCode = 1;
  }
} else {
  let q = Promise.resolve();
  const rl = readline.createInterface({ input: process.stdin });
  rl.on('line', (l) => {
    if (!l.trim()) return;
    let m;
    try {
      m = JSON.parse(l);
    } catch {
      return;
    }
    q = q.then(() => handle(m));
  });
}

import { asunto, cuerpo, comprobante, nombreArchivo, carpeta } from './textos.js';
const b64 = (u) => { let s = ''; for (let i = 0; i < u.length; i += 8192) s += String.fromCharCode(...u.subarray(i, i + 8192)); return btoa(s); };
const igual = (a, b) => { if (!a || !b || a.length !== b.length) return false; let d = 0; for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i); return d === 0; };
const di = (o, status = 200) => new Response(JSON.stringify(o), { status, headers: { 'content-type': 'application/json' } });

async function rpc(env, fn, args) {
  let nueva; try { nueva = JSON.parse(env.SUPABASE_SECRET_KEYS).default; } catch { /* proyecto con claves antiguas */ }
  const k = env.CLAVE_BASE || nueva || env.SUPABASE_SERVICE_ROLE_KEY;
  const r = await fetch(env.SUPABASE_URL + '/rest/v1/rpc/' + fn, { method: 'POST', headers: { apikey: k, ...(k.startsWith('sb_') ? {} : { authorization: 'Bearer ' + k }), 'content-type': 'application/json' }, body: JSON.stringify(args) });
  const t = await r.text();
  if (!r.ok) throw new Error(fn + ' ' + r.status + ' ' + t.slice(0, 200));
  return t ? JSON.parse(t) : null;
}
// Resend firma sus avisos con Svix: HMAC-SHA256 de "id.fecha.cuerpo".
export async function firmaValida(secreto, h, texto, ahora = Date.now()) {
  const id = h.get('svix-id'), ts = h.get('svix-timestamp'), f = h.get('svix-signature');
  if (!secreto || !id || !ts || !f || !(Math.abs(ahora / 1000 - Number(ts)) < 300)) return false;
  const k = await crypto.subtle.importKey('raw', Uint8Array.from(atob(secreto.replace(/^whsec_/, '')), (c) => c.charCodeAt(0)), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']);
  const s = b64(new Uint8Array(await crypto.subtle.sign('HMAC', k, new TextEncoder().encode(`${id}.${ts}.${texto}`))));
  return f.split(' ').some((x) => igual(x.replace(/^v1,/, ''), s));
}
const sha = async (u) => [...new Uint8Array(await crypto.subtle.digest('SHA-256', u))].map((x) => x.toString(16).padStart(2, '0')).join('');
// Guarda un archivo en el Drive de GMR Labs, mediante su Apps Script. Repetirlo no crea duplicados.
async function aDrive(env, ruta, nombre, tipo, u, idem) {
  const r = await fetch(env.DRIVE_URL, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ clave: env.CLAVE_DRIVE, ruta, nombre, tipo, idem, sha: await sha(u), contenido: b64(u) }), signal: AbortSignal.timeout(60000) });
  const j = await r.json().catch(() => ({}));
  if (!j.id) throw new Error('Drive ' + r.status + ' ' + (j.error || ''));
  return j.id;
}
async function unir(env) {
  const r = await fetch(env.DRIVE_URL, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ clave: env.CLAVE_DRIVE, unir: true }), signal: AbortSignal.timeout(60000) });
  const j = await r.json().catch(() => ({ error: 'no respondió el programa de Drive; revisar cómo se publicó' }));
  return { unido: j.unido === true, motivo: j.error };
}
async function archivar(env) {
  let n = 0;
  for (const a of await rpc(env, 'ch_cola_archivo', { cuantos: 2 })) try {
    const c = a.charla, pdf = await comprobante(c), nom = nombreArchivo(c).replace(/\.pdf$/, ' ' + c.id + (c.anul ? ' ANULADO' : ''));
    const ip = await aDrive(env, carpeta(c), nom + '.pdf', 'application/pdf', pdf, a.id + '-pdf');
    const ij = await aDrive(env, [...carpeta(c), 'Respaldo de datos'], nom + '.json', 'application/json', new TextEncoder().encode(JSON.stringify(a.respaldo)), a.id + '-datos');
    await rpc(env, 'ch_archivado', { i: a.id, sha: await sha(pdf), pdf: ip, datos: ij }); n++;
  } catch (e) { console.error('Archivo', e.message); }
  return n;
}
// Las claves internas las genera la base y viven en Vault: nadie las escribe ni las copia. Se recuerdan 5 minutos.
let conf, leida = 0;
async function completa(env, fresca) {
  if (env.CLAVE_CORREO) return env;
  if (fresca || !conf || Date.now() - leida > 300000) { conf = await rpc(env, 'ch_config', {}); leida = Date.now(); }
  return { ...env, ...conf };
}
export async function manejar(req, entorno) {
  if (req.method !== 'POST') return di({ error: 'POST' }, 405);
  const env = await completa(entorno, new URL(req.url).pathname.endsWith('/unir'));
  if (new URL(req.url).pathname.endsWith('/evento')) {
    const t = await req.text();
    if (!await firmaValida(env.RESEND_WEBHOOK_SECRET, req.headers, t)) return di({ error: 'firma' }, 401);
    const e = JSON.parse(t), que = { 'email.delivered': 'entregado', 'email.bounced': 'rebote', 'email.suppressed': 'rebote', 'email.failed': 'rebote' }[e.type];
    // Si el aviso llega antes de guardar el identificador, se pide a Resend que lo repita.
    if (que && e.data?.email_id && !await rpc(env, 'ch_evento', { ext: e.data.email_id, que, cuando: e.created_at })) return di({ error: 'no registrado' }, Date.now() - Date.parse(e.created_at) < 600000 ? 503 : 200);
    return di({ ok: true });
  }
  if (!env.CLAVE_CORREO || !igual(req.headers.get('x-clave'), env.CLAVE_CORREO)) return di({ error: 'clave' }, 401);
  if (new URL(req.url).pathname.endsWith('/respaldo')) {
    const u = new TextEncoder().encode(JSON.stringify(await rpc(env, 'ch_respaldo', {})));
    const h = new Date().toLocaleString('sv-SE', { timeZone: 'America/Santiago' }).slice(0, 19).replace(' ', ' hora ').replaceAll(':', '-');
    const id = await aDrive(env, ['Respaldo diario', h.slice(0, 4)], 'Personas y bitacora ' + h + '.json', 'application/json', u, 'dia-' + h);
    await rpc(env, 'ch_respaldado', { archivo: id });
    return di({ id });
  }
  // Une la base con el programa de Drive. Se usa una sola vez, apenas se publica.
  if (new URL(req.url).pathname.endsWith('/unir')) return di(env.DRIVE_URL ? await unir(env) : { unido: false, motivo: 'falta drive_url' });
  // Mientras falte algún dato de envío, los correos quedan esperando.
  const cola = env.RESEND_API_KEY && env.CORREO_DE && env.DIRECCION ? await rpc(env, 'ch_cola', { cuantos: 25 }) : [];
  let ok = 0;
  for (const [n, a] of cola.entries()) {
    let ext = null, huella = null, error = null, parar = false, cupo = false;
    try {
      const m = { from: env.CORREO_DE, to: [a.correo], subject: asunto(a), html: cuerpo(a, env.DIRECCION) };
      if (env.CORREO_RESPUESTA) m.reply_to = env.CORREO_RESPUESTA;
      if (a.tipo === 'copia') { const pdf = await comprobante(a.charla); huella = await sha(pdf); m.attachments = [{ filename: nombreArchivo(a.charla), content: b64(pdf) }]; }
      // La clave de idempotencia evita que un reintento mande el mismo correo dos veces.
      const manda = () => fetch((env.RESEND_URL || 'https://api.resend.com') + '/emails', { method: 'POST', headers: { authorization: 'Bearer ' + env.RESEND_API_KEY, 'content-type': 'application/json', 'idempotency-key': a.id }, body: JSON.stringify(m) });
      let r = await manda(), j = await r.json().catch(() => ({}));
      for (let v = 0; v < 5 && r.status === 429 && !/quota/.test(j.name); v++) { await new Promise((s) => setTimeout(s, 1100)); r = await manda(); j = await r.json().catch(() => ({})); }
      if (r.ok && j.id) { ext = j.id; ok++; }
      else if (r.status === 409 && !/concurrent/.test(j.name)) { ext = 'repetido-' + a.id; ok++; } // Resend ya lo había aceptado en un intento anterior.
      else if (r.status === 409) console.error('Resend 409', j.name);
      else if (r.status === 422 || r.status === 400) error = 'Correo rechazado: ' + String(j.message || r.status).slice(0, 120);
      else { console.error('Resend', r.status, j.name); parar = true; cupo = /quota/.test(j.name); } // Cupo o caída: queda pendiente y se reintenta.
    } catch (e) { console.error('Correo', a.tipo, e.message); }
    if (ext || error) await rpc(env, 'ch_enviado', { i: a.id, ext, error, sha: ext ? huella : null });
    if (parar) { const resto = cola.slice(n + 1).map((x) => x.id); if (resto.length && !cupo) await rpc(env, 'ch_soltar', { ids: resto }); break; }
    await new Promise((s) => setTimeout(s, 150));
  }
  // Drive va después: si está lento o caído, los correos ya salieron.
  let archivados = 0;
  if (env.DRIVE_URL) try { archivados = await archivar(env); } catch (e) { console.error('Archivo', e.message); }
  return di({ pendientes: cola.length, enviados: ok, archivados });
}

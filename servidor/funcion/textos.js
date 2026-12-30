import { jsPDF } from 'npm:jspdf@2.5.1';
import { fd, fh, esc, pdfR006, IMG } from './registro.gen.js';
globalThis.jspdf = { jsPDF };
const link = (c, d) => d + '/?c=' + encodeURIComponent(c.id);
export const asunto = (a) => ({ link: 'Firma tu charla: ', recordatorio: 'Te falta firmar: ', copia: 'Tu copia firmada: ' }[a.tipo] || '') + (a.charla?.mat?.replace(/\s+/g, ' ') || (a.tipo === 'codigo' ? 'Tu código para entrar a Seguridad MSMin' : 'Se restableció tu PIN de Seguridad MSMin'));
export const nombreArchivo = (c) => 'SGR-R-006 ' + c.mat.normalize('NFD').replace(/[^\w ]/g, '').slice(0, 50).trim() + ' ' + fd(c.inicio) + '.pdf';
export const carpeta = (c) => { const [, m, y] = fd(c.inicio).split('-'); return [y, m + ' ' + ['Enero', 'Febrero', 'Marzo', 'Abril', 'Mayo', 'Junio', 'Julio', 'Agosto', 'Septiembre', 'Octubre', 'Noviembre', 'Diciembre'][m - 1]]; };
export async function comprobante(c) { return new Uint8Array(await pdfR006(c, c.firmas, (k) => k.startsWith('firma:') ? c.firmas[+k.slice(6)].img : IMG[k]).arrayBuffer()); }
export function cuerpo(a, d) {
  const c = a.charla, p = (t) => `<p style="margin:0 0 14px">${t}</p>`, b = (t, u) => p(`<a href="${esc(u)}" style="display:inline-block;background:#22397F;color:#fff;padding:12px 18px;border-radius:6px;text-decoration:none;font-weight:bold">${t}</a>`);
  const firma = c && c.tipo === 'prac' ? 'Es presencial, en ' + esc(c.lugar) + '. Al terminar la práctica, entra con tu RUT, tu PIN y el código de la sala.' : 'Léela y firma con tu RUT y tu PIN.';
  const x = {
    link: () => p(`${esc(c.relator)} abrió la charla "${esc(c.mat)}" el ${fd(c.inicio)} a las ${fh(c.inicio)}. ${firma}`) + b('Ver la charla y firmar', link(c, d)) + p('Recibe firmas por 12 horas o hasta que el relator la cierre. No compartas tu PIN.'),
    recordatorio: () => p(`Aún no firmas la charla "${esc(c.mat)}", del ${fd(c.inicio)}. ${firma}`) + b('Ver la charla y firmar', link(c, d)) + p('Si no participaste, no la firmes.'),
    copia: () => p(`Adjuntamos tu copia del registro SGR-R-006 de la charla "${esc(c.mat)}". La firmaste el ${fd(c.firmas[0].ts)} a las ${fh(c.firmas[0].ts)}.`) + p(`Registro ${esc(c.id)}.<br>Código: <span style="word-break:break-all">${esc(c.hash)}</span>`) + p('Guarda este correo. Puedes comprobar que el PDF no fue modificado en <a href="' + esc(d) + '/?comprobar">Seguridad MSMin</a>. Si no fuiste tú quien firmó, avisa de inmediato al Comité Paritario.'),
    codigo: () => p('MSMin te registró en su app Seguridad MSMin, para firmar las charlas desde el teléfono. Tu código es:') + p(`<b style="font-size:26px;letter-spacing:3px">${esc(a.dato)}</b>`) + p('Vence en 7 días y sirve una sola vez. Con él creas tu PIN. No se lo entregues a nadie, tampoco al relator.') + b('Crear mi PIN', d + '/?activar'),
    cambio: () => p(`Se generó un código nuevo para tu cuenta el ${fd(a.creado)}. ${esc(a.dato)}.`) + p('Si tú no lo pediste, avisa de inmediato al Comité Paritario.'),
  }[a.tipo]();
  return `<!DOCTYPE html><html lang="es"><body style="font-family:Arial,sans-serif;font-size:16px;line-height:1.5;color:#1F2937;max-width:560px">${p('Hola, ' + esc(a.persona.nombre) + ':')}${x}<p style="font-size:13px;color:#5B6472">Seguridad MSMin, app del Comité Paritario de MSMin by SGS. Contrato 4600030865, División Chuquicamata.</p></body></html>`;
}

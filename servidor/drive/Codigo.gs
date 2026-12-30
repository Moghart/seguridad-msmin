// Seguridad MSMin: guarda en Drive los registros cerrados y el respaldo diario.
// Va en un proyecto de Apps Script de la cuenta de GMR Labs, con el servicio avanzado "Drive" (v3) activado.
// Propiedades del script: CLAVE (la misma CLAVE_DRIVE de Supabase) y CARPETA (id de la carpeta "Seguridad MSMin").
// Implementar como aplicación web: ejecutar como yo, acceso de cualquier usuario. Sin la clave no hace nada.
function doPost(e) {
  const p = PropertiesService.getScriptProperties(), di = (o) => ContentService.createTextOutput(JSON.stringify(o)).setMimeType(ContentService.MimeType.JSON);
  let d;
  try { d = JSON.parse(e.postData.contents); } catch (x) { return di({ error: 'datos' }); }
  const clave = p.getProperty('CLAVE');
  if (!clave || clave.length < 32 || huella(Utilities.newBlob(String(d.clave)).getBytes()) !== huella(Utilities.newBlob(clave).getBytes())) return di({ error: 'clave' });
  const candado = LockService.getScriptLock();
  if (!candado.tryLock(25000)) return di({ error: 'ocupado' });
  try {
    let c = p.getProperty('CARPETA'), camino = '';
    (d.ruta || []).forEach((n) => {
      // Los id de carpeta se recuerdan: Drive puede tardar en mostrar una carpeta recién creada.
      camino += '/' + n;
      let id = p.getProperty('c:' + camino);
      if (id) try { if (DriveApp.getFolderById(id).isTrashed()) id = null; } catch (x) { id = null; }
      if (!id) {
        const f = DriveApp.getFolderById(c).getFoldersByName(n);
        id = f.hasNext() ? f.next().getId() : DriveApp.getFolderById(c).createFolder(n).getId();
        p.setProperty('c:' + camino, id);
      }
      c = id;
    });
    const b = Utilities.base64Decode(d.contenido);
    if (huella(b) !== d.sha) return di({ error: 'llegó incompleto' });
    // Si un intento anterior alcanzó a guardarlo, se devuelve ese mismo archivo.
    const cache = CacheService.getScriptCache();
    let id = cache.get(d.idem);
    if (id) try { if (DriveApp.getFileById(id).isTrashed()) id = null; } catch (x) { id = null; }
    if (!id) { const ya = DriveApp.getFolderById(c).getFilesByName(d.nombre); while (!id && ya.hasNext()) { const f = ya.next(); if (String(f.getDescription()).startsWith(d.idem + ' ')) id = f.getId(); } }
    if (!id) id = Drive.Files.create({ name: d.nombre, parents: [c], mimeType: d.tipo, description: d.idem + ' ' + d.sha }, Utilities.newBlob(b, d.tipo, d.nombre), { supportsAllDrives: true }).id;
    cache.put(d.idem, id, 21600);
    bloquea(id);
    return di({ id });
  } catch (x) { console.error(x); return di({ error: 'drive' }); } finally { candado.releaseLock(); }
}
const huella = (b) => Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, b).map((x) => ('0' + (x & 255).toString(16)).slice(-2)).join('');
const bloquea = (id) => Drive.Files.update({ contentRestrictions: [{ readOnly: true, reason: 'Registro cerrado de Seguridad MSMin' }] }, id, null, { supportsAllDrives: true });

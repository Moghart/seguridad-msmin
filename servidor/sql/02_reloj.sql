-- Se ejecuta en Supabase después de publicar la función "correo".
-- Antes, guardar en Vault:  select vault.create_secret('https://PROYECTO.supabase.co/functions/v1/correo','correo_url');
--                           select vault.create_secret('CLAVE LARGA, la misma de CLAVE_CORREO','correo_clave');
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
select cron.schedule('correo-charlas','* * * * *',$$
 select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='correo_url'),
  headers:=jsonb_build_object('content-type','application/json','x-clave',(select decrypted_secret from vault.decrypted_secrets where name='correo_clave')),body:='{}'::jsonb,timeout_milliseconds:=50000)
 where exists(select 1 from charlas.avisos where enviado is null and error is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12))) or exists(select 1 from charlas.archivos where guardado is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12)))$$);
-- Respaldo diario en Drive. Cada hora mira si falta el de las últimas 20 horas, así un fallo se reintenta solo.
select cron.schedule('respaldo-charlas','30 * * * *',$$
 select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='correo_url')||'/respaldo',
  headers:=jsonb_build_object('content-type','application/json','x-clave',(select decrypted_secret from vault.decrypted_secrets where name='correo_clave')),body:='{}'::jsonb,timeout_milliseconds:=60000)
 where not exists(select 1 from charlas.respaldos where ts>now()-interval '20 hours')$$);
-- cron guarda un historial de cada ejecución: se limpia para no llenar la base.
select cron.schedule('limpia-cron','0 8 * * *',$$delete from cron.job_run_details where end_time<now()-interval '3 days'$$);

-- Se ejecuta en Supabase después de publicar la función "correo". Reemplazar @@PROYECTO@@ por el identificador del proyecto.
-- Mientras la función exija JWT, guardar además la clave pública anon (JWT) como 'correo_paso'. Para los avisos de Resend hay que apagar esa exigencia: la función revisa sus propias claves.
-- Las claves internas se generan aquí mismo, en Vault: nadie las escribe ni las copia.
do $$begin
 if 'https://@@PROYECTO@@.supabase.co' like '%@%' then raise 'Falta reemplazar el identificador del proyecto';end if;
 if not exists(select 1 from vault.secrets where name='correo_url') then perform vault.create_secret('https://@@PROYECTO@@.supabase.co/functions/v1/correo','correo_url');end if;
 if not exists(select 1 from vault.secrets where name='correo_clave') then perform vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'correo_clave');end if;
 if not exists(select 1 from vault.secrets where name='drive_clave') then perform vault.create_secret(encode(extensions.gen_random_bytes(32),'hex'),'drive_clave');end if;
end$$;
-- Tras publicar el programa de Drive:  select vault.create_secret('https://script.google.com/macros/s/.../exec','drive_url');
create or replace function public.ch_config() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_object_agg(case name when 'correo_clave' then 'CLAVE_CORREO' when 'drive_clave' then 'CLAVE_DRIVE' else 'DRIVE_URL' end,decrypted_secret) from vault.decrypted_secrets where name in('correo_clave','drive_clave','drive_url')$$;
revoke all on function public.ch_config() from public,anon,authenticated,service_role;
grant execute on function public.ch_config() to service_role;
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
select cron.schedule('correo-charlas','* * * * *',$$
 select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='correo_url'),
  headers:=jsonb_build_object('content-type','application/json','authorization',coalesce((select 'Bearer '||decrypted_secret from vault.decrypted_secrets where name='correo_paso'),''),'x-clave',(select decrypted_secret from vault.decrypted_secrets where name='correo_clave')),body:='{}'::jsonb,timeout_milliseconds:=50000)
 where exists(select 1 from charlas.avisos where enviado is null and error is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12))) or exists(select 1 from vault.secrets where name='drive_url') and exists(select 1 from charlas.archivos where guardado is null and (tomado is null or tomado<now()-interval '5 minutes'*least(intentos,12)))$$);
-- Respaldo diario en Drive. Cada hora mira si falta el de las últimas 20 horas, así un fallo se reintenta solo.
select cron.schedule('respaldo-charlas','30 * * * *',$$
 select net.http_post(url:=(select decrypted_secret from vault.decrypted_secrets where name='correo_url')||'/respaldo',
  headers:=jsonb_build_object('content-type','application/json','authorization',coalesce((select 'Bearer '||decrypted_secret from vault.decrypted_secrets where name='correo_paso'),''),'x-clave',(select decrypted_secret from vault.decrypted_secrets where name='correo_clave')),body:='{}'::jsonb,timeout_milliseconds:=60000)
 where exists(select 1 from vault.secrets where name='drive_url') and not exists(select 1 from charlas.respaldos where ts>now()-interval '20 hours')$$);
-- cron guarda un historial de cada ejecución: se limpia para no llenar la base.
select cron.schedule('limpia-cron','0 8 * * *',$$delete from cron.job_run_details where end_time<now()-interval '3 days'$$);

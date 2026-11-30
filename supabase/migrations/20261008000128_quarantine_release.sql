-- Quarentena: o supervisor ou o admin libera manualmente um ativo para a lista Aguardando (ex.: chegou à quarentena
-- sem o envio da manutenção e a aba barrou com "Serial não registrado"). Rode depois de
-- 20261008000127_quarantine_single_queue.sql. Pode rodar de novo.
--
-- Usa a mesma tabela das inclusões da conferência (quarantine_manual): o serial fica na lista até ser bipado como
-- aprovado ou reprovado.

create or replace function public.quarantine_release(p_serials text[])
returns table (serial text, ok boolean, reason text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_serial text;
begin
  if not (select public.has_any_role(array['admin', 'supervisor']::public.user_role[])) then
    raise exception 'forbidden' using errcode = '42501';
  end if;

  foreach v_serial in array coalesce(p_serials, '{}') loop
    v_serial := btrim(v_serial);
    continue when v_serial = '';
    serial := v_serial;
    if exists (select 1 from public.quarantine_pending_rows() r where lower(btrim(r.serial)) = lower(v_serial)) then
      ok := false;
      reason := 'ja_na_lista';
    else
      insert into public.quarantine_manual (serial, added_by) values (v_serial, auth.uid());
      ok := true;
      reason := null;
    end if;
    return next;
  end loop;
end;
$$;

revoke all on function public.quarantine_release(text[]) from public, anon;
grant execute on function public.quarantine_release(text[]) to authenticated;

-- O SF73XG5Q2Q6 (iPhone 14 128GB-3069), barrado na aba Quarentena em 30/11: entra na lista Aguardando.
insert into public.quarantine_manual (serial)
select 'SF73XG5Q2Q6'
 where not exists (select 1 from public.quarantine_pending_rows() r where lower(btrim(r.serial)) = 'sf73xg5q2q6')
   and not exists (select 1 from public.quarantine_manual m where m.serial_key = 'sf73xg5q2q6' and m.added_at >= '2026-11-30')
   and not exists (select 1 from public.quarantine_checks q where lower(btrim(q.serial)) = 'sf73xg5q2q6' and q.created_at >= '2026-11-30');

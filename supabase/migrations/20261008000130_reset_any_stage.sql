-- Resetar em qualquer momento (ajuste da migration 129): o reset apaga o checklist aberto do ativo em qualquer
-- etapa (desmontagem, avaliação ou manutenção), não só no Estágio 1. Rode depois de
-- 20261008000129_remove_note_stage1_reset.sql. Pode rodar de novo.
--
--   * stage1_open(p_serial): os checklists ainda não concluídos do ativo, em qualquer etapa.
--   * stage1_reset(p_serial, p_note): apaga esses checklists (marcações, cronômetro e dono); qualquer pessoa bipa e
--     começa de novo. Etapas concluídas ficam. O balão do técnico no Dia Laboratório continua (o checklist recomeça).

create or replace function public.stage1_open(p_serial text)
returns table (stage_id uuid, stage text, status text, os_number text, technician text, started_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select st.id, st.stage, st.status, so.os_number,
         coalesce(nullif(btrim(p.name), ''), p.email), st.started_at
    from public.repair_stages st
    join public.service_orders so on so.id = st.os_id
    left join public.profiles p on p.id = st.technician_id
   where (select public.has_any_role(array['admin', 'supervisor']::public.user_role[]))
     and st.serial_key = lower(btrim(coalesce(p_serial, '')))
     and st.status <> 'concluida'
   order by st.started_at desc;
$$;

revoke all on function public.stage1_open(text) from public, anon;
grant execute on function public.stage1_open(text) to authenticated;

create or replace function public.stage1_reset(p_serial text, p_note text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text := lower(btrim(coalesce(p_serial, '')));
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  st record;
  v_count integer := 0;
begin
  if not (select public.has_any_role(array['admin', 'supervisor']::public.user_role[])) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  if v_key = '' then
    raise exception 'dados incompletos' using errcode = '22023';
  end if;

  for st in
    select s.id, s.os_id, s.serial, s.stage, s.status, s.technician_id, so.os_number
      from public.repair_stages s
      join public.service_orders so on so.id = s.os_id
     where s.serial_key = v_key and s.status <> 'concluida'
     for update of s
  loop
    insert into public.repair_events (os_id, stage_id, action, detail)
    values (st.os_id, st.id, 'checklist_resetado',
            jsonb_build_object('etapa', st.stage, 'status', st.status, 'tecnico', st.technician_id)
              || case when v_note is null then '{}'::jsonb else jsonb_build_object('motivo', v_note) end);
    perform public.lab_log(
      (select a.id from public.lab_assets a where a.serial_key = v_key and a.exited_at is null limit 1),
      null, st.serial, 'checklist_resetado', st.technician_id, null,
      jsonb_build_object('etapa', st.stage, 'os', st.os_number)
        || case when v_note is null then '{}'::jsonb else jsonb_build_object('motivo', v_note) end);
    delete from public.repair_stages where id = st.id;
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke all on function public.stage1_reset(text, text) from public, anon;
grant execute on function public.stage1_reset(text, text) to authenticated;

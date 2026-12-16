-- Estágio 2: retira TODOS os ativos e desabilita de vez, sem exceção (ajuste da migration 131, que poupava o
-- checklist e montagem do próprio analista). Pode rodar sozinha (não depende da 131) e pode rodar de novo.
--
--   1) Reseta todo checklist do Estágio 2 ainda aberto (repair_stages.stage = 'manutencao', legacy = false, status
--      em andamento ou aguardando peças): apaga marcações, cronômetro e dono. Fica no log do reparo e no histórico.
--   2) Bloqueia qualquer entrada ou volta ao Estágio 2 (erro 'estagio2_desativado', que vira aviso na tela).
-- O Checklist manutenção (legacy = true) não muda.

-- 1) Reset ------------------------------------------------------------------------------------------------------------
do $$
declare
  st record;
begin
  for st in
    select s.id, s.os_id, s.serial, s.serial_key, s.status, s.technician_id, so.os_number
      from public.repair_stages s
      join public.service_orders so on so.id = s.os_id
     where s.stage = 'manutencao' and not s.legacy and s.status <> 'concluida'
     for update of s
  loop
    insert into public.repair_events (os_id, stage_id, action, detail)
    values (st.os_id, st.id, 'estagio2_resetado',
            jsonb_build_object('status', st.status, 'tecnico', st.technician_id, 'motivo', 'Estágio 2 desativado'));
    insert into public.lab_events (asset_id, balloon_id, serial, kind, actor_id, from_id, to_id, detail)
    values ((select a.id from public.lab_assets a where a.serial_key = st.serial_key and a.exited_at is null limit 1),
            null, st.serial, 'checklist_resetado', null, st.technician_id, null,
            jsonb_build_object('etapa', 'manutencao', 'os', st.os_number, 'motivo', 'Estágio 2 desativado'));
    delete from public.repair_stages where id = st.id;
  end loop;
end;
$$;

-- 2) Bloqueio, sem exceção ------------------------------------------------------------------------------------------
create or replace function public.repair_stage2_guard() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.stage = 'manutencao' and not new.legacy and new.status <> 'concluida'
     and (tg_op = 'INSERT' or old.status = 'concluida' or old.stage <> 'manutencao' or old.legacy) then
    raise exception 'estagio2_desativado' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

drop trigger if exists repair_stage2_disabled on public.repair_stages;
create trigger repair_stage2_disabled before insert or update of status, stage, legacy on public.repair_stages
  for each row execute function public.repair_stage2_guard();

-- Conferência: tem que voltar 0.
select count(*) as ainda_no_estagio2
  from public.repair_stages
 where stage = 'manutencao' and not legacy and status <> 'concluida';

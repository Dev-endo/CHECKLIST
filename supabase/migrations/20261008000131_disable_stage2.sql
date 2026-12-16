-- Reparo: o Estágio 2 (manutenção do fluxo do Reparo) foi desativado. A manutenção passa a ser só pelo Checklist
-- manutenção / Dia Laboratório. Rode depois de 20261008000130_reset_any_stage.sql. Pode rodar de novo.
--
--   1) Reseta os ativos que estão no Estágio 2 (em andamento ou aguardando peças): apaga esses checklists
--      (marcações, cronômetro e dono), como o botão Resetar. Fica no log do reparo e no histórico do Dia Laboratório.
--      Os pedidos de peça continuam no estoque, sem vínculo com o checklist.
--   2) Bloqueia a entrada no Estágio 2: nenhuma função abre (ou reabre) uma etapa de manutenção do Reparo
--      (repair_stages.stage = 'manutencao' e legacy = false). O erro 'estagio2_desativado' vira aviso na tela.
--
-- Exceção: o analista que faz ele mesmo o checklist e a montagem (Análise técnica > Checklist e montagem) continua,
-- porque essa etapa é dele e não aparece no Estágio 2 dos técnicos. O Checklist manutenção (legacy = true) não muda.

create or replace function public.repair_is_own_analysis(p_technician uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_technician = (select auth.uid())
     and exists (select 1 from public.profiles p
                  where p.id = p_technician
                    and (p.role = 'analista' or 'analista' = any (coalesce(p.extra_roles, '{}'::public.user_role[]))));
$$;

revoke all on function public.repair_is_own_analysis(uuid) from public, anon, authenticated;

-- 1) Reset ------------------------------------------------------------------------------------------------------------
do $$
declare
  st record;
begin
  for st in
    select s.id, s.os_id, s.serial, s.serial_key, s.status, s.technician_id, so.os_number
      from public.repair_stages s
      join public.service_orders so on so.id = s.os_id
      left join public.profiles p on p.id = s.technician_id
     where s.stage = 'manutencao' and not s.legacy and s.status <> 'concluida'
       -- O Checklist e montagem do próprio analista não é Estágio 2.
       and not coalesce(p.role = 'analista' or 'analista' = any (coalesce(p.extra_roles, '{}'::public.user_role[])), false)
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

-- 2) Bloqueio ---------------------------------------------------------------------------------------------------------
create or replace function public.repair_stage2_guard() returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.stage = 'manutencao' and not new.legacy and new.status <> 'concluida'
     and (tg_op = 'INSERT' or old.status = 'concluida' or old.stage <> 'manutencao' or old.legacy)
     and not public.repair_is_own_analysis(new.technician_id) then
    raise exception 'estagio2_desativado' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

drop trigger if exists repair_stage2_disabled on public.repair_stages;
create trigger repair_stage2_disabled before insert or update of status, stage, legacy on public.repair_stages
  for each row execute function public.repair_stage2_guard();

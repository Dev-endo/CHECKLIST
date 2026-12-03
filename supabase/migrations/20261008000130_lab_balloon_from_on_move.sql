-- "Seus ativos": quando o ativo troca de técnico sem novo balão (o supervisor corrige o técnico na Entrega, o checklist em
-- andamento passa para outra pessoa, o vidro devolve...), o balão guarda de quem veio. Antes só o technician_id mudava e a
-- tela não mostrava quem passou o ativo.
-- Rode depois de 20261008000129_remove_note_stage1_reset.sql. Pode rodar de novo.

create or replace function public.lab_balloon_keep_from() returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.technician_id is distinct from old.technician_id
     and new.from_id is not distinct from old.from_id
     and old.technician_id is not null then
    new.from_id := old.technician_id;
  end if;
  return new;
end;
$$;

drop trigger if exists lab_balloon_keep_from on public.lab_balloons;
create trigger lab_balloon_keep_from
  before update of technician_id on public.lab_balloons
  for each row execute function public.lab_balloon_keep_from();

-- Balões abertos que já trocaram de técnico: o último "responsavel_trocado" diz de quem veio.
update public.lab_balloons b
   set from_id = e.from_id
  from (
    select distinct on (x.balloon_id) x.balloon_id, x.from_id
      from public.lab_events x
     where x.kind = 'responsavel_trocado' and x.balloon_id is not null and x.from_id is not null
     order by x.balloon_id, x.created_at desc
  ) e
 where e.balloon_id = b.id
   and b.status in ('pendente', 'aberto')
   and b.from_id is distinct from e.from_id
   and e.from_id <> b.technician_id;

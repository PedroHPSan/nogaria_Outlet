-- Trilha de eventos (#196, sobras do #197): autoria e herança de histórico.
-- 1) Evento incluído direto pela API (papel authenticated) por quem não é gestor passa a levar o autor do login: o
--    `usuario` informado pelo cliente é trocado pelo e-mail do JWT. Eventos gravados por RPCs/gatilhos (current_user é o
--    dono da função) e por gestor, service_role, cron e migrations ficam como estão.
--    Não cobre: o operador ainda inclui evento para qualquer SKU (só que assinado por ele).
-- 2) Peça nova com o SKU de uma peça excluída herdaria o histórico dela: para quem não é gestor, criar item com SKU que já
--    tem eventos é recusado com 23505, e o cadastro automático (NewItem, desmembrar) tenta o número seguinte.
-- ⚠️ Aprovação de schema (Pedro OU Bárbara) antes de aplicar em produção. Idempotente. Rollback no fim (comentado).

create or replace function public.eventos_autor_do_login() returns trigger
language plpgsql set search_path = public as $$
declare v_email text;
begin
  if current_user <> 'authenticated' or public.pode_gerir_venda() then return new; end if;
  v_email := lower(nullif(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'email', ''));
  if v_email is null then
    raise exception 'Histórico: evento sem login.' using errcode = '42501';
  end if;
  new.usuario := v_email;
  return new;
end $$;
drop trigger if exists trg_eventos_autor_do_login on public.eventos;
create trigger trg_eventos_autor_do_login before insert on public.eventos
  for each row execute function public.eventos_autor_do_login();

-- SECURITY DEFINER: a checagem lê eventos independentemente do que a RLS mostra a quem cria a peça.
create or replace function public.itens_sku_sem_historico() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if public.pode_gerir_venda() then return new; end if;
  if exists (select 1 from eventos where sku = new.sku) then
    raise exception '%: este SKU já foi usado por uma peça excluída (tem histórico). Use outro número.', new.sku using errcode = '23505';
  end if;
  return new;
end $$;
drop trigger if exists trg_itens_sku_sem_historico on public.itens;
create trigger trg_itens_sku_sem_historico before insert on public.itens
  for each row execute function public.itens_sku_sem_historico();

-- ROLLBACK (manual):
--   drop trigger if exists trg_eventos_autor_do_login on public.eventos; drop function if exists public.eventos_autor_do_login();
--   drop trigger if exists trg_itens_sku_sem_historico on public.itens; drop function if exists public.itens_sku_sem_historico();

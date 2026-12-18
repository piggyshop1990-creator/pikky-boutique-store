-- Pikky Boutique website -> HmongLive POS.
-- When a website order becomes PAID (Stripe webhook runs mark_order_paid), this database sends the order
-- to the POS (public.import_website_order there). The POS makes a paid order, takes the stock off and adds the customer.
-- Runs in the background (pg_net), so checkout and the Stripe webhook are never slowed down or blocked.
-- The shared secret lives only in private_config('pos_import_key'); the POS keeps only its SHA-256.

create extension if not exists pg_net;

insert into public.private_config(key, value)
values ('pos_import_key', encode(extensions.gen_random_bytes(32), 'hex'))
on conflict (key) do nothing;

create or replace function public.send_order_to_pos(p_order uuid)
returns bigint language plpgsql security definer set search_path = '' as $$
declare o record; k text;
begin
  select value into k from public.private_config where key = 'pos_import_key';
  select id, name, email, address, items, subtotal, shipping, total, paid_at into o
    from public.orders where id = p_order and status in ('paid', 'shipped');
  if k is null or o.id is null then return null; end if;
  return net.http_post(
    url := 'https://yifsyhlerodjdgsjliba.supabase.co/rest/v1/rpc/import_website_order',
    headers := jsonb_build_object('Content-Type', 'application/json', 'apikey', 'sb_publishable_PD5nIgsOBj_g8weG-ReKsA_-ST5VIGD'),
    body := jsonb_build_object('p_key', k, 'p_order', jsonb_build_object(
      'id', o.id, 'name', o.name, 'email', o.email, 'address', o.address, 'items', o.items,
      'subtotal', o.subtotal, 'shipping', o.shipping, 'total', o.total, 'paid_at', o.paid_at)));
end $$;
revoke all on function public.send_order_to_pos(uuid) from public, anon, authenticated;

create or replace function public.orders_paid_to_pos()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'paid' and old.status is distinct from 'paid' then
    begin
      perform public.send_order_to_pos(new.id);
    exception when others then
      raise warning 'send_order_to_pos failed: %', sqlerrm; -- never block the payment update
    end;
  end if;
  return new;
end $$;
revoke all on function public.orders_paid_to_pos() from public, anon, authenticated;

drop trigger if exists orders_paid_to_pos on public.orders;
create trigger orders_paid_to_pos after update of status on public.orders
  for each row execute function public.orders_paid_to_pos();

-- Invites: a short code the owner hands a friend. Entered in the app, it is exchanged once for a guest
-- key of the friend's own (see horme_guests). Only the SHA-256 of a code is kept.

create table if not exists public.horme_invites (
  code_hash text primary key check (code_hash ~ '^[0-9a-f]{64}$'),
  note text not null default '',
  created_at timestamptz not null default now(),
  used_at timestamptz,
  guest text references public.horme_guests (guest) on update cascade on delete set null
);

alter table public.horme_invites enable row level security;

-- Spends an unused invite on a new guest with the given key. Returns the guest's name, or null when the
-- code is unknown or already spent.
create or replace function public.horme_redeem_invite(p_code_hash text, p_key_hash text) returns text
language plpgsql security definer set search_path = public as $$
declare
  invite record;
  name text;
begin
  select * into invite from horme_invites where code_hash = p_code_hash and used_at is null for update;
  if not found then return null; end if;
  name := 'guest-' || substr(md5(random()::text || clock_timestamp()::text), 1, 10);
  insert into horme_guests (key_hash, guest) values (p_key_hash, name);
  update horme_invites set used_at = now(), guest = name where code_hash = p_code_hash;
  return name;
end;
$$;

-- A guest's new key in place of the old one (the old link stops working at once). Returns the guest's
-- name, or null when the old key is not a guest's.
create or replace function public.horme_rotate_guest_key(p_old_hash text, p_new_hash text) returns text
language sql security definer set search_path = public as $$
  update horme_guests set key_hash = p_new_hash where key_hash = p_old_hash returning guest
$$;

revoke all on function public.horme_redeem_invite(text, text) from public, anon, authenticated;
revoke all on function public.horme_rotate_guest_key(text, text) from public, anon, authenticated;

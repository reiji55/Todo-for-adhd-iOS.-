-- Guests: other people (friends) with a bridge link of their own. Each guest's records sit apart from the
-- owner's table and from every other guest's, under the guest's name; the link's key is kept only as its
-- SHA-256, so the table alone never gives a working link.

create table if not exists public.horme_guests (
  key_hash text primary key check (key_hash ~ '^[0-9a-f]{64}$'),
  guest text not null unique check (guest ~ '^[a-z0-9_-]{1,40}$'),
  created_at timestamptz not null default now()
);

create table if not exists public.horme_guest_records (
  guest text not null references public.horme_guests (guest) on update cascade on delete cascade,
  id text not null
    check (id = 'session' or id ~ '^(task|idea|card|routine|project|list|item)_[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}$'),
  payload jsonb not null check (payload->>'id' = id and (payload->>'version')::int = 1 and jsonb_typeof(payload->'fields') = 'object'),
  updated_at timestamptz not null default now(),
  primary key (guest, id)
);

-- Only the edge function (service role) reads and writes; no public policies.
alter table public.horme_guests enable row level security;
alter table public.horme_guest_records enable row level security;

-- horme_merge for one guest: field by field, the larger stamp wins.
create or replace function public.horme_guest_merge(who text, incoming jsonb) returns setof public.horme_guest_records
language plpgsql security definer set search_path = public as $$
declare
  rec jsonb;
  current_fields jsonb;
  key text;
  field jsonb;
  merged jsonb;
begin
  if not exists (select 1 from horme_guests where guest = who) then
    raise exception 'unknown guest';
  end if;
  for rec in select * from jsonb_array_elements(incoming) loop
    if (rec->>'version')::int is distinct from 1 or jsonb_typeof(rec->'fields') is distinct from 'object' then
      raise exception 'unsupported record %', rec->>'id';
    end if;
    select payload->'fields' into current_fields from horme_guest_records where guest = who and id = rec->>'id' for update;
    if current_fields is null then
      insert into horme_guest_records (guest, id, payload) values (who, rec->>'id', rec)
        on conflict (guest, id) do nothing;
      if not found then
        select payload->'fields' into current_fields from horme_guest_records where guest = who and id = rec->>'id' for update;
      end if;
    end if;
    if current_fields is not null then
      merged := current_fields;
      for key, field in select * from jsonb_each(rec->'fields') loop
        if not (merged ? key) or horme_stamp_greater(field->'stamp', merged->key->'stamp') then
          merged := jsonb_set(merged, array[key], field);
        end if;
      end loop;
      if merged is distinct from current_fields then
        update horme_guest_records set payload = jsonb_set(payload, '{fields}', merged), updated_at = now()
          where guest = who and id = rec->>'id';
      end if;
    end if;
    return query select * from horme_guest_records where guest = who and id = rec->>'id';
  end loop;
end;
$$;

revoke all on function public.horme_guest_merge(text, jsonb) from public, anon, authenticated;

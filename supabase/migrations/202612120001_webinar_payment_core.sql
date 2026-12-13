begin;

-- Fail closed before DDL if the supplied production shape has drifted.
do $$
declare
  t text;
  d text;
  n integer;
begin
  if to_regclass('public.webinar_registrations') is null
     or to_regclass('public.webinar_payments') is null
     or to_regclass('public.admin_users') is null then
    raise exception 'Required table missing; inspect schema before applying';
  end if;

  if not (select relrowsecurity from pg_class where oid='public.webinar_registrations'::regclass)
     or not (select relrowsecurity from pg_class where oid='public.webinar_payments'::regclass)
     or not (select relrowsecurity from pg_class where oid='public.admin_users'::regclass) then
    raise exception 'Expected RLS enabled on all three existing tables';
  end if;

  select count(*) into n from information_schema.columns
   where table_schema='public' and table_name='webinar_registrations'
     and column_name in ('id','full_name','mobile','email','address','registered_at','payment_status','payment_id');
  if n <> 8 then raise exception 'webinar_registrations required columns differ'; end if;

  select count(*) into n from information_schema.columns
   where table_schema='public' and table_name='webinar_payments'
     and column_name in ('id','registration_id','razorpay_payment_link_id','razorpay_reference_id','razorpay_payment_id','amount','currency','payment_status','payment_url','created_at','paid_at');
  if n <> 11 then raise exception 'webinar_payments required columns differ'; end if;

  select data_type into t from information_schema.columns where table_schema='public' and table_name='webinar_registrations' and column_name='id';
  if t <> 'uuid' then raise exception 'webinar_registrations.id must be uuid; found %', t; end if;
  select data_type into t from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name='id';
  if t <> 'uuid' then raise exception 'webinar_payments.id must be uuid; found %', t; end if;
  select data_type into t from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name='registration_id';
  if t <> 'uuid' then raise exception 'webinar_payments.registration_id must be uuid; found %', t; end if;

  foreach t in array array['full_name','mobile','email','address','payment_status','payment_id'] loop
    select data_type into d from information_schema.columns where table_schema='public' and table_name='webinar_registrations' and column_name=t;
    if d not in ('text','character varying','character') then raise exception 'Unexpected webinar_registrations.% type: %',t,d; end if;
  end loop;
  foreach t in array array['razorpay_payment_link_id','razorpay_reference_id','razorpay_payment_id','currency','payment_status','payment_url'] loop
    select data_type into d from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name=t;
    if d not in ('text','character varying','character') then raise exception 'Unexpected webinar_payments.% type: %',t,d; end if;
  end loop;
  select data_type into t from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name='amount';
  if t not in ('integer','bigint','numeric') then raise exception 'Unsupported webinar_payments.amount type: %',t; end if;

  -- A reservation starts before contacting Razorpay, so these columns must allow NULL.
  if (select is_nullable from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name='razorpay_payment_link_id') <> 'YES'
     or (select is_nullable from information_schema.columns where table_schema='public' and table_name='webinar_payments' and column_name='payment_url') <> 'YES' then
    raise exception 'Payment link ID and payment_url must allow NULL for safe reservation';
  end if;

  if not exists (
    select 1 from pg_constraint c
    where c.conrelid='public.webinar_registrations'::regclass and c.contype='p'
      and array_length(c.conkey,1)=1
      and c.conkey[1]=(select attnum from pg_attribute where attrelid='public.webinar_registrations'::regclass and attname='id' and not attisdropped)
  ) then raise exception 'webinar_registrations primary key must be exactly (id)'; end if;
  if not exists (
    select 1 from pg_constraint c
    where c.conrelid='public.webinar_payments'::regclass and c.contype='p'
      and array_length(c.conkey,1)=1
      and c.conkey[1]=(select attnum from pg_attribute where attrelid='public.webinar_payments'::regclass and attname='id' and not attisdropped)
  ) then raise exception 'webinar_payments primary key must be exactly (id)'; end if;
  if not exists (
    select 1 from pg_constraint c
    where c.conrelid='public.webinar_payments'::regclass and c.contype='f'
      and c.confrelid='public.webinar_registrations'::regclass
      and array_length(c.conkey,1)=1 and array_length(c.confkey,1)=1
      and c.conkey[1]=(select attnum from pg_attribute where attrelid='public.webinar_payments'::regclass and attname='registration_id' and not attisdropped)
      and c.confkey[1]=(select attnum from pg_attribute where attrelid='public.webinar_registrations'::regclass and attname='id' and not attisdropped)
  ) then raise exception 'webinar_payments.registration_id must reference webinar_registrations(id)'; end if;
  -- Accept either a UNIQUE constraint or a standalone valid, non-partial,
  -- single-column unique index. Do not create duplicate uniqueness objects.
  if not exists (
    select 1 from pg_index i join pg_attribute a on a.attrelid=i.indrelid and a.attname='razorpay_payment_link_id' and not a.attisdropped
    where i.indrelid='public.webinar_payments'::regclass and i.indisunique and i.indisvalid
      and i.indpred is null and i.indnatts=1 and i.indkey[0]=a.attnum
  ) then raise exception 'Unique webinar_payments.razorpay_payment_link_id guarantee missing'; end if;
  if not exists (
    select 1 from pg_index i join pg_attribute a on a.attrelid=i.indrelid and a.attname='razorpay_reference_id' and not a.attisdropped
    where i.indrelid='public.webinar_payments'::regclass and i.indisunique and i.indisvalid
      and i.indpred is null and i.indnatts=1 and i.indkey[0]=a.attnum
  ) then raise exception 'Unique webinar_payments.razorpay_reference_id guarantee missing'; end if;
  if exists (select 1 from pg_constraint c where c.conrelid='public.webinar_payments'::regclass and c.contype='c'
             and pg_get_constraintdef(c.oid,true) ilike '%payment_status%') then
    raise exception 'Unexpected payment_status CHECK; inspect statuses before continuing';
  end if;
  if exists (select 1 from pg_constraint c where c.conrelid='public.webinar_registrations'::regclass and c.contype='c'
             and pg_get_constraintdef(c.oid,true) ilike '%payment_status%') then
    raise exception 'Unexpected registration payment_status CHECK; inspect before continuing';
  end if;
  -- Existing captured amounts must remain unknown unless the source data proves
  -- them. Refuse a pre-existing incompatible amount_paid column rather than
  -- silently changing its defaults or nullability.
  if exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='webinar_payments' and column_name='amount_paid'
      and (data_type<>'integer' or is_nullable<>'YES' or column_default is not null)
  ) then
    raise exception 'Existing webinar_payments.amount_paid must be nullable integer without a default';
  end if;
  if not exists (select 1 from information_schema.columns where table_schema='public' and table_name='admin_users' and column_name='user_id' and data_type='uuid' and is_nullable='NO') then
    raise exception 'Verified admin_users.user_id UUID NOT NULL schema not found';
  end if;
  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='Allow public registration' and roles=array['anon']::name[]
      and cmd='INSERT' and permissive='PERMISSIVE' and qual is null
      and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')
        = 'lengthtrimbothfromfull_name>0andlengthtrimbothfrommobile>0andlengthtrimbothfromemail>0andlengthtrimbothfromaddress>0'
  ) then raise exception 'Allow public registration policy differs; inspect before applying'; end if;
  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='Allow public insert' and roles=array['public']::name[]
      and cmd='INSERT' and permissive='PERMISSIVE' and qual is null
      and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')='true'
  ) then raise exception 'Allow public insert policy differs; inspect before applying'; end if;
  select count(*) into n from pg_policies
   where schemaname='public' and tablename='webinar_registrations' and cmd='INSERT' and permissive='PERMISSIVE';
  if n <> 2 or exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations' and cmd='INSERT' and permissive='PERMISSIVE'
      and policyname not in ('Allow public registration','Allow public insert')
  ) then
    raise exception 'Registration INSERT policy set differs; inspect policies before applying';
  end if;
  if exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='webinar_registration_payment_guard'
      and not (roles @> array['anon','authenticated']::name[] and cardinality(roles)=2
        and cmd='INSERT' and permissive='RESTRICTIVE'
        and qual is null
        and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')
          = 'payment_statusisnullorpayment_status=''pending''::textandpayment_idisnull')
  ) then raise exception 'Existing payment guard policy differs; inspect before applying'; end if;
  if exists (select 1 from pg_policies where schemaname='public' and tablename='webinar_payments') then
    raise exception 'Unexpected webinar_payments policies; inspect before applying';
  end if;
end $$;

alter table public.webinar_registrations
  add column if not exists submission_key uuid,
  add column if not exists registration_reference text,
  add column if not exists status_token_hash text;

alter table public.webinar_payments
  add column if not exists attempt_key uuid,
  add column if not exists amount_paid integer,
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists creation_error_code text;

create unique index if not exists webinar_registrations_submission_key_uq on public.webinar_registrations(submission_key);
create unique index if not exists webinar_registrations_reference_uq on public.webinar_registrations(registration_reference);
create unique index if not exists webinar_payments_attempt_key_uq on public.webinar_payments(attempt_key);
create index if not exists webinar_payments_registration_created_idx on public.webinar_payments(registration_id,created_at desc);

create table if not exists public.webinar_payment_webhook_events (
  event_id text primary key,
  event_type text not null,
  processed_at timestamptz not null default now()
);
create table if not exists public.webinar_rate_limits (
  fingerprint text primary key,
  window_started_at timestamptz not null,
  request_count integer not null check (request_count >= 0)
);
alter table public.webinar_payment_webhook_events enable row level security;
alter table public.webinar_rate_limits enable row level security;
revoke all on public.webinar_payment_webhook_events from anon,authenticated;
revoke all on public.webinar_rate_limits from anon,authenticated;
grant all on public.webinar_payment_webhook_events to service_role;
grant all on public.webinar_rate_limits to service_role;

-- Preserve both existing registration INSERT policies during the transition.
-- This restrictive guard applies to both client roles so neither can submit
-- Paid state or a payment_id through either permissive policy.
do $$
begin
  if not exists (select 1 from pg_policies where schemaname='public' and tablename='webinar_registrations' and policyname='webinar_registration_payment_guard') then
    create policy webinar_registration_payment_guard
      on public.webinar_registrations as restrictive for insert to anon, authenticated
      with check ((payment_status is null or payment_status='Pending') and payment_id is null);
  end if;
end $$;

create or replace function public.consume_webinar_rate_limit(p_fingerprint text,p_limit integer,p_window_seconds integer)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare v_count integer;
begin
  if p_fingerprint !~ '^[a-f0-9]{64}$' or p_limit < 1 or p_limit > 100 or p_window_seconds < 1 or p_window_seconds > 86400 then
    raise exception 'Invalid rate limit parameters';
  end if;
  insert into public.webinar_rate_limits(fingerprint,window_started_at,request_count)
  values(p_fingerprint,now(),1)
  on conflict(fingerprint) do update
  set request_count=case when webinar_rate_limits.window_started_at < now()-make_interval(secs=>p_window_seconds) then 1 else webinar_rate_limits.request_count+1 end,
      window_started_at=case when webinar_rate_limits.window_started_at < now()-make_interval(secs=>p_window_seconds) then now() else webinar_rate_limits.window_started_at end
  returning request_count into v_count;
  return v_count <= p_limit;
end $$;
revoke all on function public.consume_webinar_rate_limit(text,integer,integer) from public,anon,authenticated;
grant execute on function public.consume_webinar_rate_limit(text,integer,integer) to service_role;

create or replace function public.reserve_webinar_payment_attempt(
  p_submission_key uuid,p_attempt_key uuid,p_status_token_hash text,p_registration_reference text,
  p_razorpay_reference_id text,p_full_name text,p_mobile text,p_email text,p_address text
) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
  v_registration_id uuid;
  v_existing_hash text;
  v_registration_reference text;
  v_payment public.webinar_payments%rowtype;
  v_registration_status text;
begin
  if p_submission_key is null or p_attempt_key is null
     or p_status_token_hash !~ '^[a-f0-9]{64}$'
     or p_registration_reference !~ '^LCA-[0-9a-fA-F-]{36}$'
     or p_razorpay_reference_id <> p_registration_reference
     or length(trim(p_full_name))=0 or length(trim(p_mobile))=0
     or length(trim(p_email))=0 or length(trim(p_address))=0 then
    raise exception 'Invalid registration reservation';
  end if;

  select id,status_token_hash,registration_reference,payment_status
    into v_registration_id,v_existing_hash,v_registration_reference,v_registration_status
    from public.webinar_registrations where submission_key=p_submission_key for update;

  if v_registration_id is null then
    insert into public.webinar_registrations(id,full_name,mobile,email,address,registered_at,payment_status,payment_id,submission_key,registration_reference,status_token_hash)
    values(gen_random_uuid(),trim(p_full_name),trim(p_mobile),lower(trim(p_email)),trim(p_address),now(),'Pending',null,p_submission_key,p_registration_reference,p_status_token_hash)
    on conflict(submission_key) do nothing
      returning id,registration_reference,status_token_hash,payment_status into v_registration_id,v_registration_reference,v_existing_hash,v_registration_status;

    if v_registration_id is null then
      select id,status_token_hash,registration_reference,payment_status into v_registration_id,v_existing_hash,v_registration_reference,v_registration_status
      from public.webinar_registrations where submission_key=p_submission_key for update;
    end if;
  end if;

  if v_registration_status='Paid' then raise exception 'Registration already paid'; end if;

  if v_existing_hash is not null and v_existing_hash<>p_status_token_hash then raise exception 'Registration capability mismatch'; end if;
  if v_existing_hash is null then
    update public.webinar_registrations set status_token_hash=p_status_token_hash
    where id=v_registration_id;
  end if;

  select * into v_payment from public.webinar_payments where attempt_key=p_attempt_key for update;
  if found then
    if v_payment.registration_id<>v_registration_id then raise exception 'Attempt key already bound'; end if;
    return jsonb_build_object('registration_id',v_registration_id,'registration_reference',v_registration_reference,
      'attempt_id',v_payment.id,'reference_id',v_payment.razorpay_reference_id,'payment_url',v_payment.payment_url,
      'payment_status',v_payment.payment_status,'should_create',false);
  end if;

  -- Fail closed after any earlier attempt. A late paid webhook can arrive after
  -- a provider-side expiry/cancellation event, so terminal local state alone
  -- is not sufficient evidence that a replacement link is safe.
  select * into v_payment from public.webinar_payments
   where registration_id=v_registration_id
   order by created_at desc limit 1 for update;
  if found then
    return jsonb_build_object('registration_id',v_registration_id,'registration_reference',v_registration_reference,
      'attempt_id',v_payment.id,'reference_id',v_payment.razorpay_reference_id,'payment_url',v_payment.payment_url,
      'payment_status',v_payment.payment_status,'should_create',false);
  end if;

  insert into public.webinar_payments(id,registration_id,razorpay_reference_id,amount,currency,payment_status,payment_url,attempt_key,created_at,updated_at,amount_paid)
  values(gen_random_uuid(),v_registration_id,p_razorpay_reference_id,29900,'INR','Creating',null,p_attempt_key,now(),now(),0)
  returning * into v_payment;

  return jsonb_build_object('registration_id',v_registration_id,'registration_reference',v_registration_reference,
    'attempt_id',v_payment.id,'reference_id',v_payment.razorpay_reference_id,'payment_url',null,
    'payment_status',v_payment.payment_status,'should_create',true);
end $$;
revoke all on function public.reserve_webinar_payment_attempt(uuid,uuid,text,text,text,text,text,text,text) from public,anon,authenticated;
grant execute on function public.reserve_webinar_payment_attempt(uuid,uuid,text,text,text,text,text,text,text) to service_role;

drop function if exists public.set_webinar_payment_link_result(uuid,text,text,boolean);
create or replace function public.set_webinar_payment_link_result(p_attempt_id uuid,p_reference_id text,p_link_id text,p_payment_url text,p_creation_uncertain boolean)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare
  v_registration_id uuid;
  v_rows integer;
begin
  if p_attempt_id is null or coalesce(p_reference_id,'')='' then raise exception 'Attempt ID and reference ID required'; end if;

  -- Read the parent ID without locking the payment row. Every state-changing
  -- path then acquires locks in registration -> payment order.
  select registration_id into v_registration_id
    from public.webinar_payments
   where id=p_attempt_id and razorpay_reference_id=p_reference_id;
  if not found or v_registration_id is null then return false; end if;

  perform 1 from public.webinar_registrations where id=v_registration_id for update;
  if not found then return false; end if;

  if p_creation_uncertain then
    update public.webinar_payments set payment_status='Needs Review',creation_error_code='PROVIDER_RESULT_AMBIGUOUS',updated_at=now()
    where id=p_attempt_id and registration_id=v_registration_id and razorpay_reference_id=p_reference_id and payment_status='Creating';
  else
    if coalesce(p_link_id,'')='' or coalesce(p_payment_url,'')='' then raise exception 'Link response required'; end if;
    update public.webinar_payments set razorpay_payment_link_id=p_link_id,payment_url=p_payment_url,payment_status='Pending',updated_at=now()
    where id=p_attempt_id and registration_id=v_registration_id and razorpay_reference_id=p_reference_id and payment_status='Creating';
  end if;
  get diagnostics v_rows=row_count;
  return v_rows=1;
end $$;
revoke all on function public.set_webinar_payment_link_result(uuid,text,text,text,boolean) from public,anon,authenticated;
grant execute on function public.set_webinar_payment_link_result(uuid,text,text,text,boolean) to service_role;

create or replace function public.process_webinar_payment_link_event(
  p_event_id text,p_event_type text,p_reference_id text,p_link_id text,p_payment_id text,
  p_amount integer,p_amount_paid integer,p_currency text,p_link_status text,p_provider_payment_status text
) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
  v_payment public.webinar_payments%rowtype;
  v_registration_id uuid;
  v_registration_status text;
  v_inserted integer;
  v_cancel jsonb;
  v_duplicate boolean;
begin
  if coalesce(p_event_id,'')='' or length(p_event_id)>255 then raise exception 'Invalid event id'; end if;
  insert into public.webinar_payment_webhook_events(event_id,event_type) values(p_event_id,p_event_type)
  on conflict(event_id) do nothing;
  get diagnostics v_inserted=row_count;
  v_duplicate := v_inserted=0;

  -- All paths lock registration first, then payment rows in stable ID order.
  select registration_id into v_registration_id from public.webinar_payments
   where razorpay_reference_id=p_reference_id and razorpay_payment_link_id=p_link_id;
  if v_registration_id is null then raise exception 'Payment Link/reference mismatch'; end if;
  select payment_status into v_registration_status from public.webinar_registrations
   where id=v_registration_id for update;
  if not found then raise exception 'Registration missing for payment'; end if;
  perform id from public.webinar_payments where registration_id=v_registration_id order by id for update;
  select * into v_payment from public.webinar_payments
   where registration_id=v_registration_id and razorpay_reference_id=p_reference_id and razorpay_payment_link_id=p_link_id;
  if not found then raise exception 'Payment Link/reference mismatch'; end if;
  if v_duplicate then
    select coalesce(jsonb_agg(jsonb_build_object('attempt_id',id,'reference_id',razorpay_reference_id,'link_id',razorpay_payment_link_id) order by id)
                    filter (where razorpay_payment_link_id is not null),'[]'::jsonb)
      into v_cancel from public.webinar_payments
     where registration_id=v_registration_id and id<>v_payment.id and payment_status='Needs Review'
       and creation_error_code='ANOTHER_ATTEMPT_PAID';
    return jsonb_build_object('duplicate',true,'attempts_to_cancel',v_cancel);
  end if;
  if v_payment.payment_status='Paid' then return jsonb_build_object('duplicate',false,'already_paid',true,'attempts_to_cancel','[]'::jsonb); end if;
  if p_amount<>29900 or p_currency<>'INR' then raise exception 'Amount/currency mismatch'; end if;

  v_cancel := '[]'::jsonb;
  if p_event_type='payment_link.paid' then
    if p_link_status<>'paid' or p_amount_paid<>29900 or p_provider_payment_status<>'captured' or coalesce(p_payment_id,'')='' then
      raise exception 'Payment not fully captured';
    end if;
    update public.webinar_payments set payment_status='Paid',razorpay_payment_id=p_payment_id,amount_paid=p_amount_paid,paid_at=coalesce(paid_at,now()),updated_at=now()
      where id=v_payment.id and payment_status<>'Paid';
    if v_registration_status='Paid' then
      update public.webinar_payments set creation_error_code='MULTIPLE_VERIFIED_PAYMENTS',updated_at=now()
       where id=v_payment.id;
    end if;
    update public.webinar_registrations set payment_status='Paid',payment_id=coalesce(nullif(payment_id,''),p_payment_id) where id=v_registration_id;
    with other_attempts as (
      update public.webinar_payments set payment_status='Needs Review',creation_error_code='ANOTHER_ATTEMPT_PAID',updated_at=now()
       where registration_id=v_registration_id and id<>v_payment.id
         and payment_status in ('Creating','Pending','Partially Paid')
       returning id,razorpay_reference_id,razorpay_payment_link_id,payment_status
    )
    select coalesce(jsonb_agg(jsonb_build_object('attempt_id',id,'reference_id',razorpay_reference_id,'link_id',razorpay_payment_link_id)
                              order by id) filter (where razorpay_payment_link_id is not null),'[]'::jsonb)
      into v_cancel from other_attempts;
  elsif p_event_type='payment_link.partially_paid' then
    if p_link_status<>'partially_paid' or p_amount_paid<1 or p_amount_paid>=29900 then raise exception 'Invalid partial payment'; end if;
    update public.webinar_payments set payment_status='Partially Paid',amount_paid=p_amount_paid,updated_at=now() where id=v_payment.id and payment_status not in ('Paid','Cancelled','Expired');
  elsif p_event_type='payment_link.cancelled' then
    update public.webinar_payments set payment_status='Cancelled',updated_at=now() where id=v_payment.id and payment_status not in ('Paid','Expired');
  elsif p_event_type='payment_link.expired' then
    update public.webinar_payments set payment_status='Expired',updated_at=now() where id=v_payment.id and payment_status not in ('Paid','Cancelled');
  else raise exception 'Unsupported event type';
  end if;
  return jsonb_build_object('duplicate',false,'processed',true,'registration_was_paid',v_registration_status='Paid','attempts_to_cancel',v_cancel);
end $$;
revoke all on function public.process_webinar_payment_link_event(text,text,text,text,text,integer,integer,text,text,text) from public,anon,authenticated;
grant execute on function public.process_webinar_payment_link_event(text,text,text,text,text,integer,integer,text,text,text) to service_role;

create or replace function public.confirm_webinar_payment_link_cancel(p_attempt_id uuid,p_reference_id text,p_link_id text)
returns boolean language plpgsql security definer set search_path=public,pg_temp as $$
declare v_registration_id uuid; v_rows integer;
begin
  -- Maintain the same registration-before-payment lock order as reservation/webhooks.
  select registration_id into v_registration_id from public.webinar_payments
   where id=p_attempt_id and razorpay_reference_id=p_reference_id and razorpay_payment_link_id=p_link_id;
  if v_registration_id is null then return false; end if;
  perform 1 from public.webinar_registrations where id=v_registration_id for update;
  update public.webinar_payments set payment_status='Cancelled',updated_at=now()
   where id=p_attempt_id and registration_id=v_registration_id and razorpay_reference_id=p_reference_id
     and razorpay_payment_link_id=p_link_id and payment_status='Needs Review'
     and creation_error_code='ANOTHER_ATTEMPT_PAID';
  get diagnostics v_rows=row_count;
  return v_rows=1;
end $$;
revoke all on function public.confirm_webinar_payment_link_cancel(uuid,text,text) from public,anon,authenticated;
grant execute on function public.confirm_webinar_payment_link_cancel(uuid,text,text) to service_role;

commit;

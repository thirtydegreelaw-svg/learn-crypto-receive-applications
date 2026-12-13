-- Apply manually only after the create-webinar-payment Edge Function and
-- webinar.html flow have been deployed and verified end to end.
-- This file is intentionally outside supabase/migrations so a batch migration
-- run cannot remove the legacy policy before that readiness gate is met.
begin;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='Allow public insert' and roles=array['public']::name[]
      and cmd='INSERT' and permissive='PERMISSIVE' and qual is null
      and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')='true'
  ) then raise exception 'Expected unrestricted Allow public insert policy not found'; end if;

  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='Allow public registration' and roles=array['anon']::name[]
      and cmd='INSERT' and permissive='PERMISSIVE' and qual is null
      and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')
        = 'lengthtrimbothfromfull_name>0andlengthtrimbothfrommobile>0andlengthtrimbothfromemail>0andlengthtrimbothfromaddress>0'
  ) then raise exception 'Validated Allow public registration policy differs'; end if;

  if not exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='webinar_registrations'
      and policyname='webinar_registration_payment_guard'
      and roles @> array['anon','authenticated']::name[] and cardinality(roles)=2
      and cmd='INSERT' and permissive='RESTRICTIVE' and qual is null
      and regexp_replace(lower(coalesce(with_check,'')), '[[:space:]()]', '', 'g')
        = 'payment_statusisnullorpayment_status=''pending''::textandpayment_idisnull'
  ) then raise exception 'Payment-state restrictive guard is missing or differs'; end if;
end $$;

-- The sole policy removed here is the explicitly verified unrestricted policy.
drop policy "Allow public insert" on public.webinar_registrations;

commit;

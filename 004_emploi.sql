-- Propre.sn v2 : plateforme emploi / prestations. À exécuter APRÈS 001, 002, 003.
-- Correspondance : provider = candidat/prestataire, client = employeur. Rien n'est supprimé.

alter table public.profiles
  add column first_name text, add column last_name text, add column birth_date date,
  add column gender text check (gender in ('F','M','X')),
  add column region text, add column city text, add column district text, add column address text,
  add column terms_accepted_at timestamptz, add column privacy_accepted_at timestamptz;
grant update (first_name,last_name,gender,region,city,district,address) on public.profiles to authenticated; -- birth_date non modifiable

create table public.professional_categories(id serial primary key, slug text unique not null, name text not null, sort int not null default 0);
insert into public.professional_categories(slug,name,sort) values
 ('femme-de-menage','Femme de ménage',1),('femme-de-chambre','Femme de chambre',2),('cuisiniere','Cuisinière',3),
 ('nounou','Nounou et garde d''enfants',4),('gardiennage','Gardiennage',5),('chauffeur','Chauffeur',6),('jardinier','Jardinier',7),
 ('agent-entretien','Agent d''entretien',8),('secretaire','Secrétaire',9),('informaticien','Informaticien',10),
 ('technicien','Technicien',11),('autres','Autres professions',12);

create table public.employers(
  id uuid primary key references public.clients(id) on delete cascade,
  employer_type text not null default 'individual' check (employer_type in ('individual','company')),
  company_name text, sector text, registration_number text); -- registration_number : jamais public

create table public.candidates(
  id uuid primary key references public.providers(id) on delete cascade,
  category_id int references public.professional_categories(id),
  headline text not null default '' check (length(headline) <= 120),
  availability_text text not null default '',
  contract_types text[] not null default '{}',
  expected_rate int check (expected_rate >= 0),
  rate_unit text not null default 'month' check (rate_unit in ('hour','day','month','mission')),
  verified boolean not null default false); -- attribué par l'admin uniquement

create table public.skills(id uuid primary key default gen_random_uuid(), candidate_id uuid not null references public.candidates(id) on delete cascade, name text not null check (length(name) between 2 and 60), unique(candidate_id,name));
create table public.experiences(id uuid primary key default gen_random_uuid(), candidate_id uuid not null references public.candidates(id) on delete cascade, title text not null, employer_name text, start_date date, end_date date, description text check (length(description) <= 800));
create table public.education(id uuid primary key default gen_random_uuid(), candidate_id uuid not null references public.candidates(id) on delete cascade, diploma text not null, institution text, year int check (year between 1950 and 2100));

-- Données personnelles sensibles : lisibles par leur seul propriétaire (même pas l'admin, même pas les employeurs)
create table public.private_details(
  user_id uuid primary key references public.profiles(id) on delete cascade,
  marital_status text check (marital_status in ('celibataire','marie','divorce','veuf')),
  dependents int check (dependents between 0 and 30),
  housing text check (housing in ('proprietaire','locataire','heberge','autre')),
  mobility text, has_license boolean, has_vehicle boolean);

create table public.contact_shares(owner_id uuid references public.profiles(id) on delete cascade, shared_with uuid references public.profiles(id) on delete cascade, created_at timestamptz default now(), primary key(owner_id,shared_with));

create table public.job_offers(
  id uuid primary key default gen_random_uuid(),
  employer_id uuid not null references public.employers(id) on delete cascade,
  category_id int references public.professional_categories(id),
  title text not null check (length(title) between 5 and 120), description text not null check (length(description) between 20 and 3000),
  contract_type text not null, region text, city text, district text,
  salary_min int check (salary_min >= 0), salary_max int check (salary_max >= salary_min),
  salary_unit text not null default 'month' check (salary_unit in ('hour','day','month','mission')),
  status text not null default 'open' check (status in ('open','closed','filled','removed')),
  sponsored_until timestamptz, created_at timestamptz not null default now());

create table public.applications(
  id uuid primary key default gen_random_uuid(),
  job_offer_id uuid not null references public.job_offers(id) on delete cascade,
  candidate_id uuid not null references public.candidates(id) on delete cascade,
  origin text not null default 'candidate' check (origin in ('candidate','invitation')),
  message text check (length(message) <= 1000),
  status text not null default 'sent' check (status in ('sent','invited','accepted','refused','withdrawn')),
  created_at timestamptz not null default now(), unique(job_offer_id,candidate_id));

create table public.interviews(
  id uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.applications(id) on delete cascade,
  scheduled_at timestamptz not null, location text, note text,
  status text not null default 'planned' check (status in ('planned','done','cancelled')));

create table public.profile_views(employer_id uuid references public.profiles(id) on delete cascade, candidate_id uuid references public.candidates(id) on delete cascade, viewed_month date not null, primary key(employer_id,candidate_id,viewed_month));

-- Monétisation : formules par type de compte, tarifs modifiables par l'admin
alter table public.subscription_plans add column audience text not null default 'candidate' check (audience in ('candidate','employer'));
insert into public.subscription_plans(code,name,price_fcfa,audience,features) values ('employer_premium','Employeur Premium',10000,'employer','{"profils":"illimités"}');
insert into public.platform_settings values ('free_profile_views_per_month','5'),('job_sponsor_week_price','3000');
alter table public.subscriptions drop constraint subscriptions_provider_id_fkey, add foreign key (provider_id) references public.profiles(id) on delete cascade; -- provider_id = id de l'abonné (candidat OU employeur)
alter table public.payments add column job_offer_id uuid references public.job_offers(id);
alter table public.payments drop constraint payments_kind_check, add check (kind in ('booking','subscription','sponsor','job_sponsor'));
alter table public.transactions drop constraint transactions_type_check, add check (type in ('booking','subscription','sponsor','job_sponsor','commission','refund'));

create index on public.candidates(category_id); create index on public.skills(candidate_id);
create index on public.experiences(candidate_id); create index on public.education(candidate_id);
create index on public.job_offers(status, created_at desc); create index on public.job_offers(employer_id); create index on public.job_offers(category_id);
create index on public.applications(candidate_id); create index on public.applications(job_offer_id); create index on public.profiles(region, city);

-- Inscription : âge, CGU et confidentialité vérifiés côté base (le navigateur ne peut pas contourner)
create or replace function public.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as $$
declare m jsonb := new.raw_user_meta_data; r public.user_role := (case when m->>'role' = 'provider' then 'provider' else 'client' end)::public.user_role; bd date := nullif(m->>'birth_date','')::date;
begin
  if bd is null or bd > current_date - interval '18 years' then raise exception 'Réservé aux personnes majeures'; end if;
  if coalesce(m->>'terms','') <> 'true' or coalesce(m->>'privacy','') <> 'true' then raise exception 'Conditions générales et politique de confidentialité à accepter'; end if;
  insert into public.profiles(id,role,full_name,phone,first_name,last_name,birth_date,gender,region,city,district,address,terms_accepted_at,privacy_accepted_at)
  values (new.id,r,trim(coalesce(m->>'first_name','')||' '||coalesce(m->>'last_name','')),nullif(m->>'phone',''),m->>'first_name',m->>'last_name',bd,nullif(m->>'gender',''),m->>'region',m->>'city',m->>'district',m->>'address',now(),now());
  if r = 'provider' then
    insert into public.providers(id,age,city) values (new.id, date_part('year',age(bd)), m->>'city');
    insert into public.candidates(id,category_id) values (new.id,(select id from public.professional_categories where slug = m->>'category'));
  else
    insert into public.clients(id,address,city) values (new.id,m->>'address',m->>'city');
    insert into public.employers(id,employer_type,company_name,sector,registration_number) values (new.id,case when m->>'employer_type'='company' then 'company' else 'individual' end,m->>'company_name',m->>'sector',m->>'registration_number');
  end if;
  return new;
end $$;

-- Vie privée : le profil complet n'est plus visible des contreparties ; seule une vue réduite l'est
drop policy p_sel on public.profiles;
create policy p_sel on public.profiles for select using (id = auth.uid() or public.is_admin());
create view public.public_profiles as select id, role, avatar_url, trim(coalesce(first_name,'')||' '||coalesce(left(last_name,1)||'.','')) as display_name from public.profiles where status='active';
grant select on public.public_profiles to anon, authenticated;

create view public.candidate_directory as
select c.id, pr.avatar_url, trim(coalesce(pr.first_name,'')||' '||coalesce(left(pr.last_name,1)||'.','')) as display_name,
  cat.slug as category_slug, cat.name as category, c.headline, p.bio, pr.region, pr.city, pr.district,
  date_part('year', age(pr.birth_date))::int as age, c.availability_text, c.contract_types, c.expected_rate, c.rate_unit, c.verified,
  (select coalesce(array_agg(s.name order by s.name),'{}') from public.skills s where s.candidate_id = c.id) as skills,
  coalesce((select s.plan_code from public.subscriptions s where s.provider_id = c.id and s.status='active' and s.ends_at > now() limit 1),'free') as plan,
  coalesce(p.sponsored_until > now(), false) as sponsored,
  (select round(avg(stars),1) from public.reviews where provider_id = c.id) as rating,
  (select count(*) from public.reviews where provider_id = c.id) as reviews_count
from public.candidates c join public.providers p on p.id = c.id join public.profiles pr on pr.id = c.id
left join public.professional_categories cat on cat.id = c.category_id
where p.validated and pr.status='active' and pr.avatar_url is not null and c.headline <> '';
grant select on public.candidate_directory to anon, authenticated;

create view public.job_feed as
select j.id, j.title, j.description, j.contract_type, j.region, j.city, j.district, j.salary_min, j.salary_max, j.salary_unit, j.created_at,
  cat.name as category, cat.slug as category_slug, coalesce(nullif(e.company_name,''), pp.display_name) as employer_name, coalesce(j.sponsored_until > now(), false) as sponsored
from public.job_offers j join public.employers e on e.id = j.employer_id join public.public_profiles pp on pp.id = j.employer_id
left join public.professional_categories cat on cat.id = j.category_id where j.status = 'open';
grant select on public.job_feed to anon, authenticated;

create function public.public_stats() returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('candidates',(select count(*) from public.candidate_directory),'employers',(select count(*) from public.employers),
    'open_offers',(select count(*) from public.job_offers where status='open'),'applications',(select count(*) from public.applications)) $$;
grant execute on function public.public_stats() to anon, authenticated;

create function public.owns_offer(p_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select exists(select 1 from public.job_offers where id = p_id and employer_id = auth.uid()) $$;
create function public.owns_application(p_id uuid) returns boolean language sql stable security definer set search_path = '' as $$ select exists(select 1 from public.applications a join public.job_offers j on j.id=a.job_offer_id where a.id = p_id and j.employer_id = auth.uid()) $$;

-- Profil complet d'un candidat : limité pour les employeurs gratuits
create function public.view_candidate(p_id uuid) returns jsonb language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid(); lim int; used int; m date := date_trunc('month',now())::date;
begin
  if u is null then raise exception 'Connexion requise'; end if;
  if not exists(select 1 from public.candidate_directory where id = p_id) then raise exception 'Profil introuvable'; end if;
  if u <> p_id and not public.is_admin() then
    if (select role from public.profiles where id = u) <> 'client' then raise exception 'Réservé aux employeurs'; end if;
    if not exists(select 1 from public.subscriptions where provider_id = u and plan_code='employer_premium' and status='active' and ends_at > now())
       and not exists(select 1 from public.profile_views where employer_id=u and candidate_id=p_id and viewed_month=m) then
      select value::int into lim from public.platform_settings where key='free_profile_views_per_month';
      select count(*) into used from public.profile_views where employer_id=u and viewed_month=m;
      if used >= lim then raise exception 'Limite mensuelle atteinte : passez à Premium'; end if;
    end if;
    insert into public.profile_views values (u,p_id,m) on conflict do nothing;
  end if;
  return jsonb_build_object(
    'experiences',(select coalesce(jsonb_agg(to_jsonb(e) - 'candidate_id' order by e.start_date desc nulls last),'[]'::jsonb) from public.experiences e where e.candidate_id = p_id),
    'education',(select coalesce(jsonb_agg(to_jsonb(d) - 'candidate_id' order by d.year desc nulls last),'[]'::jsonb) from public.education d where d.candidate_id = p_id));
end $$;

-- Coordonnées : privées tant que le propriétaire ne choisit pas de les partager
create function public.share_contact(p_to uuid) returns void language plpgsql security definer set search_path = '' as $$
begin if not public.can_message(p_to) then raise exception 'Partage impossible'; end if;
  insert into public.contact_shares(owner_id,shared_with) values (auth.uid(),p_to) on conflict do nothing; perform public.notify(p_to,'Un utilisateur vous a communiqué ses coordonnées'); end $$;
create function public.revoke_contact(p_to uuid) returns void language sql security definer set search_path = '' as $$ delete from public.contact_shares where owner_id = auth.uid() and shared_with = p_to $$;
create function public.get_contact(p_owner uuid) returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not exists(select 1 from public.contact_shares where owner_id = p_owner and shared_with = auth.uid()) then raise exception 'Coordonnées non partagées'; end if;
  return (select jsonb_build_object('phone',pr.phone,'email',u.email) from public.profiles pr join auth.users u on u.id = pr.id where pr.id = p_owner);
end $$;

-- Candidatures et invitations
create function public.applications_before_insert() returns trigger language plpgsql security definer set search_path = '' as $$
declare j public.job_offers;
begin
  select * into j from public.job_offers where id = new.job_offer_id and status = 'open';
  if not found then raise exception 'Offre indisponible'; end if;
  if auth.uid() = new.candidate_id then new.origin := 'candidate'; new.status := 'sent'; perform public.notify(j.employer_id,'Nouvelle candidature : '||j.title);
  elsif j.employer_id = auth.uid() then new.origin := 'invitation'; new.status := 'invited'; perform public.notify(new.candidate_id,'Invitation à postuler : '||j.title);
  else raise exception 'Action non autorisée'; end if;
  return new;
end $$;
create trigger trg_app_ins before insert on public.applications for each row execute function public.applications_before_insert();

create function public.respond_application(p_id uuid, p_action text) returns void language plpgsql security definer set search_path = '' as $$
declare a public.applications; j public.job_offers; u uuid := auth.uid(); s text;
begin
  select * into a from public.applications where id = p_id for update; select * into j from public.job_offers where id = a.job_offer_id;
  if a.id is null or u not in (a.candidate_id, j.employer_id) then raise exception 'Introuvable'; end if;
  if u = j.employer_id and a.status = 'sent' and p_action in ('accept','refuse') then s := case p_action when 'accept' then 'accepted' else 'refused' end;
  elsif u = a.candidate_id and a.status = 'invited' and p_action in ('accept','refuse') then s := case p_action when 'accept' then 'accepted' else 'refused' end;
  elsif u = a.candidate_id and a.status in ('sent','invited') and p_action = 'withdraw' then s := 'withdrawn';
  else raise exception 'Action impossible'; end if;
  update public.applications set status = s where id = p_id;
  perform public.notify(case when u = j.employer_id then a.candidate_id else j.employer_id end, 'Candidature "'||j.title||'" : '||s);
end $$;

create function public.interviews_notify() returns trigger language plpgsql security definer set search_path = '' as $$
begin perform public.notify((select candidate_id from public.applications where id = new.application_id),'Entretien proposé le '||to_char(new.scheduled_at,'DD/MM/YYYY HH24:MI')); return new; end $$;
create trigger trg_interview after insert on public.interviews for each row execute function public.interviews_notify();

-- Confirmation de paiement (remplace la version 002) : ajoute la mise en avant d'offres
create or replace function public.confirm_payment(p_id uuid, p_ref text default null) returns void language plpgsql security definer set search_path = '' as $$
declare p public.payments; b public.bookings; rate numeric; c int; pl public.subscription_plans; cur public.subscriptions; base timestamptz;
begin
  select * into p from public.payments where id = p_id and status = 'pending' for update;
  if not found then return; end if;
  update public.payments set status='confirmed', confirmed_at=now(), external_ref=coalesce(p_ref, external_ref) where id = p_id;
  insert into public.transactions(user_id,payment_id,type,amount) values (p.user_id,p.id,p.kind,p.amount);
  if p.kind = 'booking' then
    select * into b from public.bookings where id = p.booking_id for update;
    select value::numeric into rate from public.platform_settings where key='commission_rate'; c := round(b.price * rate / 100);
    update public.bookings set status='paid', paid_at=now(), commission_amount=c where id = b.id;
    insert into public.commissions(booking_id,payment_id,rate,amount) values (b.id,p.id,rate,c);
    insert into public.transactions(user_id,payment_id,type,amount) values (b.provider_id,p.id,'commission',c);
    perform public.notify(b.provider_id,'Paiement reçu pour une réservation'); perform public.notify(b.client_id,'Paiement confirmé');
  elsif p.kind = 'subscription' then
    select * into pl from public.subscription_plans where code = p.plan_code;
    select * into cur from public.subscriptions where provider_id = p.user_id and status='active' and ends_at > now();
    base := case when cur.plan_code = p.plan_code then cur.ends_at else now() end;
    update public.subscriptions set status='expired' where provider_id = p.user_id and status='active';
    insert into public.subscriptions(provider_id,plan_code,starts_at,ends_at,payment_id) values (p.user_id,p.plan_code,now(),base + make_interval(days => pl.duration_days),p.id);
    perform public.notify(p.user_id,'Abonnement ' || pl.name || ' activé');
  elsif p.kind = 'job_sponsor' then
    update public.job_offers set sponsored_until = greatest(coalesce(sponsored_until,now()),now()) + interval '7 days' where id = p.job_offer_id;
    perform public.notify(p.user_id,'Offre sponsorisée pendant 7 jours');
  else
    update public.providers set sponsored_until = greatest(coalesce(sponsored_until,now()),now()) + interval '7 days' where id = p.user_id;
    perform public.notify(p.user_id,'Mise en avant activée (7 jours)');
  end if;
end $$;
revoke execute on function public.confirm_payment(uuid,text) from public, anon, authenticated;
grant execute on function public.confirm_payment(uuid,text) to service_role;

create or replace function public.admin_set_setting(p_key text, p_value text) returns void language plpgsql security definer set search_path = '' as $$
begin if not public.is_admin() then raise exception 'Accès refusé'; end if;
  if p_key not in ('commission_rate','sponsor_week_price','job_sponsor_week_price','free_profile_views_per_month') or p_value !~ '^\d+$' or (p_key='commission_rate' and p_value::int > 100) then raise exception 'Paramètre invalide'; end if;
  insert into public.platform_settings values (p_key,p_value) on conflict (key) do update set value = excluded.value; end $$;
create function public.admin_verify_candidate(p_id uuid, p_ok boolean) returns void language plpgsql security definer set search_path = '' as $$
begin if not public.is_admin() then raise exception 'Accès refusé'; end if; update public.candidates set verified = p_ok where id = p_id; end $$;
create function public.admin_set_offer_status(p_id uuid, p_status text) returns void language plpgsql security definer set search_path = '' as $$
begin if not public.is_admin() or p_status not in ('open','removed') then raise exception 'Accès refusé'; end if; update public.job_offers set status = p_status where id = p_id; end $$;

-- RLS sur toutes les nouvelles tables
revoke insert, update, delete on public.professional_categories, public.employers, public.candidates, public.skills, public.experiences, public.education,
  public.private_details, public.contact_shares, public.job_offers, public.applications, public.interviews, public.profile_views from anon, authenticated;
alter table public.professional_categories enable row level security; alter table public.employers enable row level security; alter table public.candidates enable row level security;
alter table public.skills enable row level security; alter table public.experiences enable row level security; alter table public.education enable row level security;
alter table public.private_details enable row level security; alter table public.contact_shares enable row level security; alter table public.job_offers enable row level security;
alter table public.applications enable row level security; alter table public.interviews enable row level security; alter table public.profile_views enable row level security;

create policy cat_sel on public.professional_categories for select using (true);
create policy emp_sel on public.employers for select using (id = auth.uid() or public.is_admin());
create policy emp_upd on public.employers for update using (id = auth.uid()) with check (id = auth.uid());
grant update (employer_type, company_name, sector, registration_number) on public.employers to authenticated;
create policy cand_sel on public.candidates for select using (id = auth.uid() or public.is_admin());
create policy cand_upd on public.candidates for update using (id = auth.uid()) with check (id = auth.uid());
grant update (category_id, headline, availability_text, contract_types, expected_rate, rate_unit) on public.candidates to authenticated;
grant update (bio) on public.providers to authenticated;

create policy sk_all on public.skills for all using (candidate_id = auth.uid()) with check (candidate_id = auth.uid());
create policy ex_all on public.experiences for all using (candidate_id = auth.uid()) with check (candidate_id = auth.uid());
create policy ed_all on public.education for all using (candidate_id = auth.uid()) with check (candidate_id = auth.uid());
grant insert (candidate_id,name), delete on public.skills to authenticated; grant select on public.skills to authenticated;
grant insert (candidate_id,title,employer_name,start_date,end_date,description), update (title,employer_name,start_date,end_date,description), delete on public.experiences to authenticated;
grant insert (candidate_id,diploma,institution,year), update (diploma,institution,year), delete on public.education to authenticated;

create policy pd_all on public.private_details for all using (user_id = auth.uid()) with check (user_id = auth.uid());
grant insert (user_id,marital_status,dependents,housing,mobility,has_license,has_vehicle), update (marital_status,dependents,housing,mobility,has_license,has_vehicle), delete on public.private_details to authenticated;

create policy cs_sel on public.contact_shares for select using (owner_id = auth.uid());

create policy jo_sel on public.job_offers for select using (status = 'open' or employer_id = auth.uid() or public.is_admin());
create policy jo_ins on public.job_offers for insert with check (employer_id = auth.uid());
create policy jo_upd on public.job_offers for update using (employer_id = auth.uid() and status <> 'removed') with check (employer_id = auth.uid() and status in ('open','closed','filled'));
grant insert (employer_id,category_id,title,description,contract_type,region,city,district,salary_min,salary_max,salary_unit),
      update (category_id,title,description,contract_type,region,city,district,salary_min,salary_max,salary_unit,status) on public.job_offers to authenticated;

create policy ap_sel on public.applications for select using (candidate_id = auth.uid() or public.owns_offer(job_offer_id) or public.is_admin());
create policy ap_ins on public.applications for insert with check (candidate_id = auth.uid() or public.owns_offer(job_offer_id));
grant insert (job_offer_id,candidate_id,message) on public.applications to authenticated;

create policy iv_sel on public.interviews for select using (public.owns_application(application_id) or exists(select 1 from public.applications a where a.id = application_id and a.candidate_id = auth.uid()));
create policy iv_ins on public.interviews for insert with check (public.owns_application(application_id));
create policy iv_upd on public.interviews for update using (public.owns_application(application_id)) with check (public.owns_application(application_id));
grant insert (application_id,scheduled_at,location,note), update (scheduled_at,location,note,status) on public.interviews to authenticated;

create policy pvw_sel on public.profile_views for select using (employer_id = auth.uid());

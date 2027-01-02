-- 하나해 FC 앱 서버. 표는 전부 club 스키마에 두고(외부에 노출 안 됨), 앱은 public.club_* 함수로만 드나들어요.
create schema if not exists club;
create extension if not exists pgcrypto with schema extensions;
revoke all on schema club from public;

create table if not exists club.settings(
  id int primary key default 1 check(id=1),
  setup_hash text, admin_hash text,
  push_url text, push_key text default encode(extensions.gen_random_bytes(24),'hex'), vapid jsonb,
  cfg jsonb not null default '{}'::jsonb);
insert into club.settings(id) values(1) on conflict do nothing;

create table if not exists club.members(
  name text primary key, active boolean not null default true, pin_hash text,
  tries int not null default 0, locked_until timestamptz, seen_at timestamptz, profile jsonb not null default '{}'::jsonb);
alter table club.members add column if not exists officer boolean not null default false; -- 관리자 비밀번호로 들어온 폰의 주인. 납부 확인 알림을 받아요
alter table club.members add column if not exists appointed boolean not null default false; -- 총무가 이름으로 지정한 임원. 비밀번호 없이 자기 로그인으로 임원 일을 해요
alter table club.members add column if not exists profile jsonb not null default '{}'::jsonb; -- 등번호, 포지션, 앱을 쓰기 전 기록
alter table club.members add column if not exists gone boolean not null default false; -- 장부에서 아예 빠진 사람. 쉬는 선수(active=false)는 들어올 수 있지만 이 사람은 못 들어와요
alter table club.members add column if not exists skip jsonb not null default '[]'::jsonb; -- 결장한 달 ["2027-01"]. 그달 회비는 5,000원이고, 답하지 않아도 독려와 벌금이 없어요
create table if not exists club.sessions(token_hash text primary key, member text not null references club.members on delete cascade, created_at timestamptz default now());
create table if not exists club.subs(endpoint text primary key, member text not null references club.members on delete cascade, p256dh text not null, auth text not null, created_at timestamptz default now());

create table if not exists club.matches(
  id uuid primary key default gen_random_uuid(), kickoff timestamptz not null, opponent text not null default '', memo text not null default '',
  venue jsonb not null default '{}'::jsonb, img text, -- img: 구장 캡처(data URL)
  deadline timestamptz not null, nudges timestamptz[] not null, fine_at timestamptz not null,
  nudged int not null default 0, fined boolean not null default false, cancelled boolean not null default false,
  attend jsonb not null default '{}'::jsonb, created_at timestamptz not null default now());
alter table club.matches add column if not exists lineup jsonb; -- {size,q:[{f,p:[이름]}],guests,pub} 쿼터별 라인업. pub이 없으면 임원만 봐요
alter table club.matches add column if not exists result_told boolean not null default false; -- 결과가 나왔다고 선수들에게 알렸는지
alter table club.matches add column if not exists notice boolean not null default false; -- 일정만 공지한 시합: 투표 마감, 독려, 벌금이 없어요 (deadline=kickoff, fined=true)
alter table club.matches add column if not exists told_at timestamptz; alter table club.matches add column if not exists told_n int not null default 0; -- 마지막 일정 공지를 보낸 때와 사람 수
alter table club.matches add column if not exists eve_for timestamptz; -- 전날 저녁 알림을 보낸 시합 시각. 시합 시각이 바뀌면 다시 보내요
alter table club.matches add column if not exists cancel_why text not null default ''; -- 취소한 이유
alter table club.matches add column if not exists result jsonb; -- {us,them,goals:[{n,a}],mom,note}
create table if not exists club.foes(name text primary key, en text not null default '', logo text, updated_at timestamptz not null default now()); alter table club.foes enable row level security; -- 상대 팀 로고와 영어 이름. 한 번 넣으면 다음 시합에도 써요
create table if not exists club.votes(match uuid references club.matches on delete cascade, member text references club.members on delete cascade,
  choice text not null check(choice in('yes','no')), reason text not null default '', at timestamptz not null default now(), late boolean not null default false, primary key(match,member));
create table if not exists club.tactics(
  id uuid primary key default gen_random_uuid(), match uuid not null references club.matches on delete cascade, title text not null, scene jsonb not null, secs numeric not null default 0,
  published_at timestamptz, due_at timestamptz, reminded boolean not null default false, closed boolean not null default false, updated_at timestamptz not null default now());
alter table club.tactics add column if not exists meta jsonb not null default '{}'::jsonb; -- {q:[쿼터],sits:[상황]}
create table if not exists club.views(tactic uuid references club.tactics on delete cascade, member text references club.members on delete cascade,
  pct int not null default 0, started_at timestamptz not null default now(), done_at timestamptz, primary key(tactic,member));
create table if not exists club.notifs(
  id bigint generated always as identity primary key, member text not null references club.members on delete cascade, kind text not null, title text not null, body text not null default '', url text not null default '#home',
  match uuid references club.matches on delete cascade, tactic uuid references club.tactics on delete cascade,
  created_at timestamptz not null default now(), push text not null default 'queued' check(push in('queued','taken','sent','nosub','failed')), push_at timestamptz, read_at timestamptz);
create index if not exists notifs_queue on club.notifs(push) where push in('queued','taken');
create index if not exists notifs_member on club.notifs(member,id desc);
create table if not exists club.rules(id uuid primary key default gen_random_uuid(), ord numeric not null, title text not null, body text not null default '', updated_at timestamptz not null default now());
create table if not exists club.rule_log(id bigint generated always as identity primary key, rule uuid, at timestamptz not null default now(), act text not null, title text not null, body text not null default '');
create table if not exists club.fines(
  id uuid primary key default gen_random_uuid(), member text not null references club.members on delete cascade, match uuid references club.matches on delete set null, kind text not null,
  amount int not null default 0 check(amount>=0), points int not null default 0 check(points>=0), reason text not null, status text not null default 'due' check(status in('due','paid','waived','hold')),
  note text not null default '', created_at timestamptz not null default now(), settled_at timestamptz);
alter table club.fines add column if not exists claimed_at timestamptz; -- 회원이 '냈어요'를 누른 때. 임원이 승인하면 paid, 돌려보내면 다시 비워요
alter table club.fines add column if not exists reminded_at timestamptz;
-- 월 회비: 누가 냈는지는 통장 장부(임원 폰)가 정하고, 여기에는 알림에 필요한 만큼만 올라와요
create table if not exists club.dues(
  member text not null references club.members on delete cascade, month text not null check(month ~ '^\d{4}-\d{2}$'), amount int not null, late int not null default 0, due date not null, paid boolean not null default false,
  claimed_at timestamptz, approved_at timestamptz, note text not null default '', reminded_at timestamptz, primary key(member,month));
alter table club.dues enable row level security;
alter table club.settings add column if not exists ledger_at timestamptz; -- 통장 기록을 마지막으로 올린 때
alter table club.settings add column if not exists checked_at timestamptz; -- 임원이 관리 현황에서 '확인했어요'를 누른 때
alter table club.settings add column if not exists checked_by text;
alter table club.settings add column if not exists digest_at timestamptz;
alter table club.settings add column if not exists tick_at timestamptz;
create unique index if not exists fines_once on club.fines(member,match,kind) where match is not null; -- 같은 시합에 같은 이유로 두 번 매기지 않아요

-- 어쩔 수 없는 사정: 마감 뒤 참석 변경(want yes/no)이나 붙은 벌금(want waive)에 사유를 보내고, 임원이 승인하거나 거절해요. 사유는 임원과 본인만 봐요
create table if not exists club.asks(
  id uuid primary key default gen_random_uuid(), member text not null references club.members on delete cascade, match uuid references club.matches on delete cascade, fine uuid references club.fines on delete cascade,
  want text not null check(want in('yes','no','waive')), reason text not null, status text not null default 'open' check(status in('open','ok','no','cancel')), note text not null default '', decided_by text,
  reminded boolean not null default false, created_at timestamptz not null default now(), decided_at timestamptz);
alter table club.asks enable row level security;
create unique index if not exists asks_vote on club.asks(member,match) where status='open' and fine is null;
create unique index if not exists asks_fine on club.asks(fine) where status='open' and fine is not null;

-- 할 일(task) · 자유 투표(poll) · 공지(note)
create table if not exists club.posts(
  id uuid primary key default gen_random_uuid(), kind text not null check(kind in('task','poll','note')), title text not null, body text not null default '', url text not null default '',
  opts jsonb not null default '[]', multi boolean not null default false, secret boolean not null default false, auto text not null default '', who jsonb,
  due_at timestamptz, every int not null default 0, next_at timestamptz, told int not null default 0, late boolean not null default false, full_told boolean not null default false,
  closed_at timestamptz, created_by text, created_at timestamptz not null default now());
create table if not exists club.replies(post uuid references club.posts on delete cascade, member text references club.members on delete cascade, pick int[] not null default '{}', by_admin boolean not null default false, at timestamptz not null default now(), primary key(post,member));
alter table club.posts enable row level security; alter table club.replies enable row level security;
-- 댓글: 시합이나 공지·투표·할 일에 달아요
create table if not exists club.says(id bigint generated always as identity primary key, match uuid references club.matches on delete cascade, post uuid references club.posts on delete cascade, member text not null references club.members on delete cascade, body text not null check(char_length(body) between 1 and 300), at timestamptz not null default now(), check((match is null)<>(post is null)));
create index if not exists says_match on club.says(match); create index if not exists says_post on club.says(post); alter table club.says enable row level security;

-- ───────── 내부 도구 ─────────
create or replace function club.conf() returns jsonb language sql stable as $$
  select '{"duesBefore":3,"duesEvery":3,"digest":"daily","digestHour":9,"fineDays":3,"gapHours":12,"quietFrom":22,"quietTo":8,"expireDays":90,"viewBeforeHours":3,
    "voteMiss":{"amount":5000,"points":1},"tacticMiss":{"amount":0,"points":1},"late":{"amount":3000,"points":1},"noshow":{"amount":10000,"points":2},
    "ladder":[{"at":3,"act":"다음 시합 교체 출발"},{"at":5,"act":"한 시합 출전 정지"},{"at":8,"act":"임원 회의에서 활동 여부 논의"}]}'::jsonb || cfg from club.settings where id=1 $$;
create or replace function club.h(t text) returns text language sql immutable as $$ select encode(extensions.digest(t,'sha256'),'hex') $$;
-- 총무: 관리자 비밀번호를 아는 사람. 임원: 총무이거나, 총무가 지정한 회원의 로그인(token)
create or replace function club.is_key(k text) returns boolean language sql stable as $$ select coalesce(k<>'' and club.h(k)=(select admin_hash from club.settings where id=1),false) $$;
create or replace function club.need_key(k text) returns void language plpgsql as $$ begin perform club.need_admin(k); if not club.is_key(k) then raise exception 'OWNER' using errcode='P0001'; end if; end $$; -- 임원이지만 총무가 아니면 OWNER
create or replace function club.is_admin(k text) returns boolean language sql stable as $$ select club.is_key(k) or coalesce(k<>'' and exists(select 1 from club.sessions s join club.members m on m.name=s.member where s.token_hash=club.h(k) and m.active and m.appointed),false) $$;
create or replace function club.need_admin(k text) returns void language plpgsql as $$ begin if not club.is_admin(k) then raise exception 'ADMIN' using errcode='P0001'; end if; end $$;
create or replace function club.who(t text) returns text language sql stable as $$ select s.member from club.sessions s join club.members m on m.name=s.member where s.token_hash=club.h(coalesce(t,'')) and not m.gone $$;
-- 쉬는 선수는 소식만 받아요. 투표와 할 일은 시키지 않아서 벌금도 생기지 않아요
create or replace function club.not_rest(m text) returns void language plpgsql as $$ begin if exists(select 1 from club.members where name=m and not active) then raise exception 'REST' using errcode='P0001'; end if; end $$;
create or replace function club.skips(m text, ts timestamptz) returns boolean language sql stable security definer set search_path='' as $$ select coalesce((select skip ? to_char(ts at time zone 'Asia/Seoul','YYYY-MM') from club.members where name=m),false) $$; -- 그달을 쉬는 사람인지
create or replace function club.need_member(t text) returns text language plpgsql as $$ declare m text:=club.who(t); begin if m is null then raise exception 'LOGIN' using errcode='P0001'; end if; return m; end $$;
-- 밤(22~8시)에 걸리는 알림은 아침 8시로 미뤄요
create or replace function club.daytime(ts timestamptz) returns timestamptz language plpgsql stable as $$
declare l timestamp:=ts at time zone 'Asia/Seoul'; f int:=(club.conf()->>'quietFrom')::int; t int:=(club.conf()->>'quietTo')::int; h int:=extract(hour from l);
begin
  if h>=f then return (date_trunc('day',l)+interval '1 day'+make_interval(hours=>t)) at time zone 'Asia/Seoul'; end if;
  if h<t then return (date_trunc('day',l)+make_interval(hours=>t)) at time zone 'Asia/Seoul'; end if;
  return ts; end $$;
-- 마감 → 독려 1·2·3 → 벌금. 시합까지 시간이 모자라면 간격을 줄여요
create or replace function club.plan(dl timestamptz, ko timestamptz) returns timestamptz[] language plpgsql stable as $$
declare gap interval:=make_interval(hours=>(club.conf()->>'gapHours')::int); out timestamptz[]:='{}'; t timestamptz:=dl; i int;
begin
  gap:=greatest(interval '1 hour',least(gap,(ko-dl)/4));
  for i in 1..4 loop
    t:=club.daytime(t); out:=out||t; t:=t+gap;
  end loop; return out; end $$;
create or replace function club.kick() returns void language plpgsql security definer set search_path='' as $$
declare s club.settings; begin
  select * into s from club.settings where id=1;
  if coalesce(s.push_url,'')='' or to_regnamespace('net') is null or not exists(select 1 from club.notifs where push='queued') then return; end if;
  execute 'select net.http_post(url:=$1, headers:=$2, body:=$3)' using s.push_url, jsonb_build_object('Content-Type','application/json','x-club-key',s.push_key), '{}'::jsonb;
end $$;
create or replace function club.tell(m text, k text, t text, b text, u text, mt uuid default null, tc uuid default null) returns void language sql as $$
  insert into club.notifs(member,kind,title,body,url,match,tactic) values(m,k,t,b,u,mt,tc) $$;
create or replace function club.when_ko(ts timestamptz) returns text language sql stable as $$
  select to_char(ts at time zone 'Asia/Seoul','FMMM/FMDD')||'('||(array['일','월','화','수','목','금','토'])[extract(dow from ts at time zone 'Asia/Seoul')::int+1]||') '||to_char(ts at time zone 'Asia/Seoul','HH24:MI') $$;
create or replace function club.points(m text) returns int language sql stable as $$
  select coalesce(sum(points),0)::int from club.fines where member=m and status in('due','paid') and created_at>now()-make_interval(days=>(club.conf()->>'expireDays')::int) $$;
-- 벌금·벌점이 확정되면 본인에게 알리고, 징계 단계를 새로 넘으면 그것도 알려요
create or replace function club.fine_told() returns trigger language plpgsql security definer set search_path='' as $$
declare p int; prev int; r jsonb; begin
  if new.status<>'due' or (tg_op='UPDATE' and old.status<>'hold') then return new; end if;
  p:=club.points(new.member); prev:=p-new.points;
  perform club.tell(new.member,'fine',case when new.amount>0 then '벌금 '||to_char(new.amount,'FM999,999,999')||'원' else '벌점 '||new.points||'점' end,
    new.reason||case when new.points>0 then ' · 지금 벌점 '||p||'점' else '' end,'#fines',new.match);
  for r in select * from jsonb_array_elements(club.conf()->'ladder') loop
    if prev<(r->>'at')::int and p>=(r->>'at')::int then perform club.tell(new.member,'discipline','징계 단계: '||(r->>'act'),'벌점이 '||p||'점이 됐어요. 이의가 있으면 임원에게 말해주세요.','#fines',new.match); end if;
  end loop; return new; end $$;
drop trigger if exists fine_told on club.fines;
create trigger fine_told after insert or update of status on club.fines for each row execute function club.fine_told();
create or replace function club.asking(m text, mt uuid) returns boolean language sql stable as $$ select exists(select 1 from club.asks where member=m and match=mt and fine is null and status='open') $$;
create or replace function club.fine(m text, mt uuid, k text, r text, ok boolean) returns void language plpgsql as $$
declare c jsonb:=club.conf()->k; wait boolean:=club.asking(m,mt); begin
  if coalesce((c->>'amount')::int,0)=0 and coalesce((c->>'points')::int,0)=0 then return; end if;
  insert into club.fines(member,match,kind,amount,points,reason,status,note) values(m,mt,k,(c->>'amount')::int,(c->>'points')::int,r,case when ok and not wait then 'due' else 'hold' end,
    case when wait then '참석 변경 요청을 먼저 확인해 주세요' when ok then '' else '폰 알림이 다 가지 않아서 총무 확인이 필요해요' end)
  on conflict do nothing; end $$;
-- 푸시가 실제로 나간 횟수 (알림을 안 켠 사람에게 자동 벌금을 매기지 않으려고)
create or replace function club.reached(m text, k text, mt uuid, tc uuid) returns int language sql stable as $$
  select count(*)::int from club.notifs where member=m and kind=k and (match=mt or mt is null) and (tactic=tc or tc is null) and push='sent' $$;

-- ───────── 5분마다 도는 일 ─────────
create or replace function club.tell_officers(k text, t text, b text, u text) returns void language sql as $$
  insert into club.notifs(member,kind,title,body,url) select name,k,t,b,u from club.members where active and (officer or appointed) $$;
-- 장부와 회비 일은 비밀번호로 들어온 총무 폰에만 알려요
create or replace function club.tell_keys(k text, t text, b text, u text) returns void language sql as $$
  insert into club.notifs(member,kind,title,body,url) select name,k,t,b,u from club.members where active and officer $$;
-- 회비 알림. 마감 duesBefore일 전에 한 번, 마감이 지나면 duesEvery일마다. '냈어요'를 누르면 멈춰요
create or replace function club.dues_tick(ts timestamptz) returns void language plpgsql security definer set search_path='' as $$
declare c jsonb:=club.conf(); b int:=coalesce((c->>'duesBefore')::int,3); e int:=coalesce((c->>'duesEvery')::int,3); td date:=(ts at time zone 'Asia/Seoul')::date; la timestamptz; v record; begin
  if ts<>club.daytime(ts) or extract(hour from ts at time zone 'Asia/Seoul')<10 then return; end if;
  if b>0 then for v in select d.* from club.dues d join club.members m on m.name=d.member and m.active where not d.paid and d.amount>0 and d.claimed_at is null and d.reminded_at is null and td between d.due-b and d.due loop
    perform club.tell(v.member,'dues',substr(v.month,6)::int||'월 회비 '||to_char(v.amount,'FM999,999,999')||'원',to_char(v.due,'FMMM/FMDD')||'까지 보내주세요. 보냈으면 앱에서 냈어요를 눌러주세요.','#dues');
    update club.dues set reminded_at=ts where member=v.member and month=v.month; end loop; end if;
  if e<=0 then return; end if;
  select ledger_at into la from club.settings where id=1;
  -- 마감 다음 날까지 통장 기록이 옛날 것이면 임원에게 먼저 올려 달라고 하고, 회원 알림은 하루 미뤄요
  if exists(select 1 from club.dues where not paid and amount>0 and claimed_at is null and due=td-1) and coalesce((la at time zone 'Asia/Seoul')::date,'-infinity')<=td-1 then
    if not exists(select 1 from club.notifs where kind='ledger' and created_at>ts-interval '20 hours') then perform club.tell_keys('ledger','회비 마감이 지났어요','통장 기록을 올리면 낸 사람을 빼고 미납 알림이 가요. 내일부터는 지금 기록대로 보내요.','#overview'); end if; end if;
  for v in select d.member,count(*) c,sum(d.amount+d.late*ceil((td-d.due)/7.0))::int a,string_agg(substr(d.month,6)::int||'월',', ' order by d.month) ms from club.dues d join club.members m on m.name=d.member and m.active
      where not d.paid and d.amount>0 and d.claimed_at is null and d.due<td and (d.due<td-1 or (la at time zone 'Asia/Seoul')::date>d.due)
      group by d.member having bool_or(d.reminded_at is null or (d.reminded_at at time zone 'Asia/Seoul')::date<=d.due) or max(d.reminded_at)<=ts-make_interval(days=>e) loop
    perform club.tell(v.member,'dues','회비가 아직 안 보여요',v.ms||' '||to_char(v.a,'FM999,999,999')||'원 · 이미 보냈으면 앱에서 냈어요를 눌러주세요.','#dues');
    update club.dues set reminded_at=ts where member=v.member and not paid and claimed_at is null and due<td; end loop; end $$;
-- 임원이 챙길 일. 관리 현황 화면(club.js의 todo)과 같은 항목이에요
create or replace function club.post_who(p club.posts) returns setof text language sql stable as $$ select name from club.members where active and (p.who is null or p.who ? name) $$;
create or replace function club.post_left(p club.posts) returns setof text language sql stable as $$ select w from club.post_who(p) w where not exists(select 1 from club.replies r where r.post=p.id and r.member=w) and (p.who is not null or not club.skips(w,now())) $$; -- 이름을 집어 부탁한 것이 아니면 쉬는 달에는 조르지 않아요
-- 다음 알림: every일마다, 기한이 있으면 하루 전에도 한 번. 밤에는 안 보내요
create or replace function club.post_next(ev int, due timestamptz, ts timestamptz) returns timestamptz language sql stable as $$
  select club.daytime(t) from (select least(case when ev>0 then ts+make_interval(days=>ev) end,case when due-interval '24 hours'>ts+interval '1 hour' then due-interval '24 hours' end) t) q where t is not null $$;
create or replace function club.post_tally(p club.posts) returns jsonb language sql stable as $$
  select coalesce(jsonb_agg((select count(*) from club.replies r join club.members m on m.name=r.member and m.active where r.post=p.id and (o.i-1)::int=any(r.pick)) order by o.i),'[]') from jsonb_array_elements(p.opts) with ordinality o(v,i) $$;
-- 공개 투표는 누가 골랐는지 모두에게, 비밀 투표는 임원에게도 숫자만. 할 일과 공지는 임원만 이름을 봐요
create or replace function club.post_view(p club.posts, me text, ad boolean) returns jsonb language sql stable as $$
  select to_jsonb(p)-'told'-'late'-'full_told'||jsonb_build_object('tally',club.post_tally(p),'n',(select count(*) from club.post_who(p)),'dn',(select count(*) from club.post_who(p) w where exists(select 1 from club.replies r where r.post=p.id and r.member=w)),
    'done',(select coalesce(jsonb_object_agg(r.member,jsonb_build_object('at',r.at,'by',r.by_admin)||case when r.member=me or not p.secret then jsonb_build_object('pick',to_jsonb(r.pick)) else '{}' end),'{}') from club.replies r where r.post=p.id and (ad or r.member=me or (p.kind='poll' and not p.secret)))) $$;
create or replace function club.post_nudge(p club.posts) returns int language plpgsql security definer set search_path='' as $$ declare n int; begin
  insert into club.notifs(member,kind,title,body,url)
    select w,'post',case p.kind when 'task' then '아직 안 했어요: ' when 'poll' then '투표해 주세요: ' else '확인해 주세요: ' end||p.title,case when p.due_at>now() then club.when_ko(p.due_at)||'까지예요.' when p.due_at is not null then '기한이 지났어요.' when p.kind='task' then '했으면 앱에서 했어요를 눌러주세요.' else '' end,'#post/'||p.id
    from club.post_left(p) w where not exists(select 1 from club.notifs k where k.member=w and k.url='#post/'||p.id and k.created_at>now()-interval '30 minutes');
  get diagnostics n=row_count; return n; end $$;
create or replace function club.post_end(p club.posts) returns void language plpgsql security definer set search_path='' as $$ declare t jsonb:=club.post_tally(p); mx int; w text; begin
  update club.posts set closed_at=now(),next_at=null where id=p.id and closed_at is null; if not found or p.kind<>'poll' then return; end if;
  select max(x::int) into mx from jsonb_array_elements_text(t) x; if coalesce(mx,0)=0 then return; end if;
  select string_agg(p.opts->>(i-1)::int,', ' order by i) into w from jsonb_array_elements_text(t) with ordinality q(x,i) where x::int=mx;
  insert into club.notifs(member,kind,title,body,url) select m,'post','투표 결과: '||p.title,left(w,80)||' · '||mx||'표로 가장 많아요.','#post/'||p.id from club.post_who(p) m; end $$;
create or replace function club.post_tick(ts timestamptz) returns void language plpgsql security definer set search_path='' as $$ declare p club.posts; n int; begin
  for p in select * from club.posts where closed_at is null for update loop
    if p.kind<>'task' and p.due_at<=ts then perform club.post_end(p); continue; end if;
    if p.kind='task' and p.due_at<=ts and not p.late then update club.posts set late=true where id=p.id; select count(*) into n from club.post_left(p); if n>0 then perform club.tell_officers('post','기한이 지났어요: '||p.title,'안 한 사람 '||n||'명','#post/'||p.id); end if; end if;
    if p.next_at<=ts and ts=club.daytime(ts) then
      if p.told<15 then perform club.post_nudge(p); end if; update club.posts set told=told+1,next_at=case when told<14 then club.post_next(every,due_at,ts) end where id=p.id; end if;
  end loop; end $$;
drop function if exists club.todo(timestamptz);
create or replace function club.todo(ts timestamptz, ky boolean default true) returns text[] language plpgsql stable security definer set search_path='' as $$
declare pr record; o text[]:='{}'; n int; a bigint; x club.matches; td date:=(ts at time zone 'Asia/Seoul')::date; la timestamptz; begin
  select (select count(*) from club.fines where status='due' and claimed_at is not null)+case when ky then (select count(distinct member) from club.dues where not paid and claimed_at is not null) else 0 end into n; if n>0 then o:=o||('납부 확인 '||n||'건'); end if;
  select count(*) into n from club.asks where status='open'; if n>0 then o:=o||('사유 확인 '||n||'건'); end if;
  for pr in select p.title,(select count(*) from club.post_left(p)) c from club.posts p where p.kind='task' and p.closed_at is null and p.due_at<ts+interval '1 day' loop if pr.c>0 then o:=o||('‘'||pr.title||'’ 안 한 사람 '||pr.c||'명'); end if; end loop;
  select count(*) into n from club.fines where status='hold'; if n>0 then o:=o||('벌금 확정할 사람 '||n||'명'); end if;
  select * into x from club.matches where not cancelled and kickoff>ts and kickoff<ts+interval '10 days' order by kickoff limit 1;
  if found then
    select count(*) into n from club.members m where m.active and not club.skips(m.name,x.kickoff) and not exists(select 1 from club.votes where match=x.id and member=m.name); if n>0 and not x.notice then o:=o||(club.when_ko(x.kickoff)||' 시합 미투표 '||n||'명'); end if;
    select count(*) into n from club.votes where match=x.id and choice='yes'; if n<coalesce((x.lineup->>'size')::int,11) and x.deadline<=ts then o:=o||('참석 '||n||'명이라 인원 부족'); end if;
    if x.kickoff<ts+interval '3 days' and not coalesce(x.lineup ? 'pub',false) then o:=o||'라인업을 아직 안 올림'::text; end if;
    select count(distinct v.member) into n from club.votes v join club.tactics t on t.match=x.id and t.published_at is not null where v.match=x.id and v.choice='yes' and not exists(select 1 from club.views w where w.tactic=t.id and w.member=v.member and w.done_at is not null); if n>0 then o:=o||('전술 안 본 사람 '||n||'명'); end if; end if;
  select count(*) into n from club.matches where not cancelled and result is null and kickoff between ts-interval '14 days' and ts-interval '3 hours'; if n>0 then o:=o||('결과를 안 적은 시합 '||n||'경기'); end if;
  select count(distinct member),sum(amount) into n,a from club.dues where not paid and amount>0 and claimed_at is null and due<td; if ky and n>0 then o:=o||('회비 미납 '||n||'명 '||to_char(a,'FM999,999,999')||'원'); end if;
  select count(distinct member),sum(amount) into n,a from club.fines where status='due' and amount>0 and claimed_at is null; if n>0 then o:=o||('벌금 미납 '||n||'명 '||to_char(a,'FM999,999,999')||'원'); end if;
  select ledger_at into la from club.settings where id=1; if ky and la<ts-interval '14 days' then o:=o||('통장 기록이 '||(td-(la at time zone 'Asia/Seoul')::date)||'일째 그대로'); end if;
  select count(*) into n from club.members m where m.active and not club.skips(m.name,ts) and not exists(select 1 from club.subs s where s.member=m.name); if n>0 then o:=o||('폰 알림을 안 켠 사람 '||n||'명'); end if;
  return o; end $$;
-- 하루 한 번(또는 월요일마다) 임원에게 현황을 알려요. 월요일에는 챙길 일이 없어도 보내요
create or replace function club.digest_tick(ts timestamptz) returns void language plpgsql security definer set search_path='' as $$
declare c jsonb:=club.conf(); md text:=coalesce(c->>'digest','daily'); l timestamp:=ts at time zone 'Asia/Seoul'; s club.settings; o text[]; mon boolean; idle int; ky boolean; who text[]; begin
  if md='off' or extract(hour from l)<coalesce((c->>'digestHour')::int,9) or ts<>club.daytime(ts) then return; end if;
  select * into s from club.settings where id=1; if (s.digest_at at time zone 'Asia/Seoul')::date=l::date then return; end if;
  mon:=extract(isodow from l)=1; if md='weekly' and not mon then return; end if;
  update club.settings set digest_at=ts where id=1;
  idle:=l::date-(coalesce(s.checked_at,(select min(created_at) from club.sessions),ts) at time zone 'Asia/Seoul')::date;
  foreach ky in array array[true,false] loop
    select array_agg(name) into who from club.members where active and case when ky then officer else appointed and not officer end; continue when who is null;
    o:=club.todo(ts,ky); continue when o='{}' and not mon;
    insert into club.notifs(member,kind,title,body,url) select w,'digest',
      case when idle>=7 then '지금 관리되고 있나요?' when o='{}' then '문제없이 관리되고 있어요' else '챙길 일이 '||array_length(o,1)||'가지 있어요' end,
      case when idle>=7 then idle||'일째 확인한 임원이 없어요.'||case when o='{}' then '' else ' '||array_to_string(o[1:3],' · ') end when o='{}' then '지금 챙길 일이 없어요.' else array_to_string(o[1:3],' · ')||case when array_length(o,1)>3 then ' 외' else '' end end,'#care' from unnest(who) w; end loop; end $$;
-- 뛸 사람: 참석으로 투표한 사람. 일정만 공지한 시합은 못 온다고 한 사람만 빼고 모두
create or replace function club.squad(mt uuid) returns setof text language sql stable security definer set search_path='' as $$
  select m.name from club.matches x join club.members m on m.active left join club.votes v on v.match=x.id and v.member=m.name where x.id=mt and (v.choice='yes' or x.notice and v.choice is null and not club.skips(m.name,x.kickoff)) $$;
-- 시합 일정 공지. to_: all 모두(쉬는 선수도) · yes 뛸 사람 · wait 아직 답 안 한 사람. 같은 내용을 10분 안에 두 번 보내지 않아요
create or replace function club.match_say(x club.matches, to_ text, msg text) returns int language plpgsql security definer set search_path='' as $$ declare n int; begin
  insert into club.notifs(member,kind,title,body,url,match)
    select z.name,'sched',z.t,z.b||z.q,'#match/'||x.id,x.id from (select m.name,
      case (x.kickoff at time zone 'Asia/Seoul')::date-(now() at time zone 'Asia/Seoul')::date when 0 then '오늘 시합이 있어요' when 1 then '내일 시합이 있어요' else '시합 일정을 알려드려요' end t,
      concat_ws(' · ',club.when_ko(x.kickoff),nullif(x.venue->>'name',''),case when x.opponent<>'' then 'vs '||x.opponent end,nullif(left(btrim(regexp_replace(coalesce(msg,''),'\s+',' ','g')),200),'')) b, case when m.active and v.member is null and not club.skips(m.name,x.kickoff) then ' · 올 수 있는지 눌러 주세요.' else '' end q
      from club.members m left join club.votes v on v.match=x.id and v.member=m.name
      where not m.gone and case to_ when 'yes' then m.name in(select club.squad(x.id)) when 'wait' then m.active and v.member is null and not club.skips(m.name,x.kickoff)
        when 'eve' then m.name in(select club.squad(x.id)) and not exists(select 1 from club.notifs k where k.member=m.name and k.match=x.id and k.kind in('sched','vote') and k.created_at>now()-interval '6 hours') else true end) z
    where not exists(select 1 from club.notifs k where k.member=z.name and k.match=x.id and k.kind='sched' and k.body in(z.b,z.b||' · 올 수 있는지 눌러 주세요.') and k.created_at>now()-interval '10 minutes');
  get diagnostics n=row_count; if n>0 then update club.matches set told_at=now(),told_n=n where id=x.id; end if; return n; end $$;
-- 시합 전날 저녁 7시: 올 사람(공지 시합은 답 안 한 사람도)에게 한 번 더. 방금 소식을 받은 사람은 빼요
create or replace function club.eve_tick(ts timestamptz) returns void language plpgsql security definer set search_path='' as $$ declare x club.matches; l timestamp:=ts at time zone 'Asia/Seoul'; begin
  if extract(hour from l) not between least(19,(club.conf()->>'quietFrom')::int-1) and 21 or ts<>club.daytime(ts) then return; end if;
  for x in select * from club.matches where not cancelled and eve_for is distinct from kickoff and (kickoff at time zone 'Asia/Seoul')::date=l::date+1 for update loop
    perform club.match_say(x,'eve',x.memo); update club.matches set eve_for=kickoff where id=x.id; end loop; end $$;
create or replace function club.tick() returns void language plpgsql security definer set search_path='' as $$
declare x record; v record; n int; begin
  if not pg_try_advisory_xact_lock(720001) then return; end if;
  update club.notifs set push='queued' where push='taken' and push_at<now()-interval '10 minutes';
  for x in select * from club.matches where not cancelled and not fined and deadline<=now() for update loop
    select count(*) into n from unnest(x.nudges) t where t<=now();
    if n>x.nudged and x.kickoff>now() then -- 서버가 쉬다 깨어나도 한 번에 몰아 보내지 않고 다음 한 번만
      n:=x.nudged+1;
      for v in select name from club.members m where m.active and not club.skips(m.name,x.kickoff) and not exists(select 1 from club.votes where match=x.id and member=m.name) loop
        perform club.tell(v.name,'nudge','투표해 주세요 ('||n||'/3)',club.when_ko(x.kickoff)||case when x.opponent<>'' then ' vs '||x.opponent else ' 시합' end||case when n=3 then ' · 마지막 안내예요. '||club.when_ko(greatest(x.fine_at,now()+interval '1 hour'))||'까지 투표하지 않으면 벌금이 생겨요.' else ' · 참석 여부를 알려주세요.' end,'#match/'||x.id,x.id);
      end loop;
      update club.matches set nudged=n, fine_at=case when n=3 then greatest(fine_at,now()+interval '1 hour') else fine_at end where id=x.id;
    elsif x.nudged>=3 and x.fine_at<=now() then
      for v in select name from club.members m where m.active and not club.skips(m.name,x.kickoff) and not exists(select 1 from club.votes where match=x.id and member=m.name) loop
        perform club.fine(v.name,x.id,'voteMiss',club.when_ko(x.kickoff)||' 시합 투표 안 함 (독려 3회)',club.reached(v.name,'nudge',x.id,null)>=3);
      end loop;
      update club.matches set fined=true where id=x.id;
    elsif x.nudged<3 and x.kickoff<=now() then update club.matches set fined=true where id=x.id; -- 독려 3번을 못 채웠으면 벌금 없이 닫아요
    end if;
  end loop;
  for x in select t.*, m.kickoff, m.notice from club.tactics t join club.matches m on m.id=t.match where t.published_at is not null and not t.closed and not m.cancelled for update of t loop
    if not x.reminded and now()>=greatest(x.published_at+(x.due_at-x.published_at)/2, x.due_at-interval '14 hours') and now()=club.daytime(now()) and x.due_at>now() then
      for v in select q.member from club.squad(x.match) q(member) where not exists(select 1 from club.views w where w.tactic=x.id and w.member=q.member and w.done_at is not null)
          and not exists(select 1 from club.notifs k where k.member=q.member and k.match=x.match and k.kind='tactic' and k.created_at>now()-interval '30 minutes') loop -- 같은 시합 전술이 여러 개여도 한 번만 알려요
        perform club.tell(v.member,'tactic','전술 영상을 아직 안 봤어요',x.title||' · '||club.when_ko(x.due_at)||'까지 봐주세요.','#play/'||x.id,x.match,x.id);
      end loop; update club.tactics set reminded=true where id=x.id;
    elsif x.due_at<=now() then
      for v in select member from club.votes where match=x.match and choice='yes' and not x.notice and not exists(select 1 from club.views w where w.tactic=x.id and w.member=votes.member and w.done_at is not null) loop -- 일정만 공지한 시합은 벌금이 없어요
        perform club.fine(v.member,x.match,'tacticMiss',club.when_ko(x.kickoff)||' 시합 전술 영상 안 봄',exists(select 1 from club.notifs k where k.member=v.member and k.match=x.match and k.kind='tactic' and k.push='sent' and k.created_at>=x.published_at));
      end loop; update club.tactics set closed=true where id=x.id;
    end if;
  end loop;
  -- 시합 전 참석 변경 요청을 3시간 넘게 아무도 안 보면 임원에게 한 번 더
  if now()=club.daytime(now()) then
    for x in select a.id,a.member,a.want,m.kickoff from club.asks a join club.matches m on m.id=a.match where a.status='open' and a.fine is null and not a.reminded and m.kickoff>now() and a.created_at<now()-interval '3 hours' for update of a loop
      perform club.tell_officers('ask','아직 확인하지 않은 요청이 있어요',x.member||' · '||club.when_ko(x.kickoff)||' 시합 '||case when x.want='yes' then '참석' else '불참' end||'으로 변경','#care'); update club.asks set reminded=true where id=x.id; end loop; end if;
  -- 안 낸 벌금: fineDays일마다 한 사람에게 한 번에. '냈어요'를 누르면 임원이 볼 때까지 멈춰요
  if now()=club.daytime(now()) and coalesce((club.conf()->>'fineDays')::int,3)>0 then
    for v in select f.member,count(*) c,sum(f.amount) a from club.fines f join club.members m on m.name=f.member and m.active where f.status='due' and f.amount>0 and f.claimed_at is null and not exists(select 1 from club.asks a where a.fine=f.id and a.status='open') group by f.member
        having max(coalesce(f.reminded_at,'-infinity'))<now()-make_interval(days=>(club.conf()->>'fineDays')::int) and min(f.created_at)<now()-make_interval(days=>(club.conf()->>'fineDays')::int) loop
      perform club.tell(v.member,'finedue','아직 안 낸 벌금이 있어요',v.c||'건 '||to_char(v.a,'FM999,999,999')||'원 · 보냈으면 앱에서 냈어요를 눌러주세요.','#fines');
      update club.fines set reminded_at=now() where member=v.member and status='due' and claimed_at is null; end loop;
    select count(*),min(claimed_at) into v from club.fines where status='due' and claimed_at is not null; -- 임원이 하루 넘게 안 보면 다시
    if v.count>0 and v.min<now()-interval '1 day' then for x in select name from club.members m where m.active and (m.officer or m.appointed) and not exists(select 1 from club.notifs where member=m.name and kind='claim' and created_at>now()-interval '1 day') loop
      perform club.tell(x.name,'claim','벌금 납부 확인이 밀려 있어요',v.count||'건을 통장에서 확인해 주세요.','#fines'); end loop; end if;
  end if;
  perform club.eve_tick(now()); perform club.post_tick(now()); perform club.dues_tick(now()); perform club.digest_tick(now()); update club.settings set tick_at=now() where id=1;
  perform club.kick();
end $$;

-- ───────── 앱이 부르는 함수 ─────────
create or replace function public.club_names() returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('ready',(select admin_hash is not null from club.settings),'names',coalesce((select jsonb_agg(jsonb_build_object('name',name,'claimed',pin_hash is not null,'rest',not active) order by not active,name) from club.members where not gone),'[]')) $$;

create or replace function public.club_setup(code text, admin_key text) returns void language plpgsql security definer set search_path='' as $$ begin
  if length(coalesce(admin_key,''))<20 then raise exception 'BAD'; end if;
  update club.settings set admin_hash=club.h(admin_key), setup_hash=null where id=1 and setup_hash is not null and setup_hash=club.h(code);
  if not found then perform pg_sleep(1); raise exception 'CODE'; end if; end $$;
create or replace function public.club_rotate(old_key text, new_key text) returns void language plpgsql security definer set search_path='' as $$ begin
  perform club.need_key(old_key); if length(coalesce(new_key,''))<20 then raise exception 'BAD'; end if;
  update club.settings set admin_hash=club.h(new_key) where id=1; update club.members set officer=false where officer; end $$; -- 비밀번호를 바꾸면 임원 폰은 새 비밀번호로 다시 들어와야 해요

create or replace function public.club_login(who text, pin text) returns jsonb language plpgsql security definer set search_path='' as $$
declare m club.members; t text; begin
  if coalesce(pin,'') !~ '^\d{4,8}$' then return jsonb_build_object('err','PIN'); end if;
  select * into m from club.members where name=who and not gone for update;
  if not found then return jsonb_build_object('err','NAME'); end if;
  if m.locked_until>now() then return jsonb_build_object('err','LOCK'); end if;
  if m.pin_hash is null then update club.members set pin_hash=extensions.crypt(pin,extensions.gen_salt('bf',8)),tries=0 where name=who;
  elsif m.pin_hash<>extensions.crypt(pin,m.pin_hash) then
    update club.members set tries=case when tries>=7 then 0 else tries+1 end, locked_until=case when tries>=7 then now()+case when m.appointed then interval '3 hours' else interval '15 minutes' end end where name=who;
    return jsonb_build_object('err','WRONG');
  else update club.members set tries=0,locked_until=null where name=who; end if;
  t:=encode(extensions.gen_random_bytes(24),'hex'); insert into club.sessions(token_hash,member) values(club.h(t),who);
  return jsonb_build_object('token',t,'name',who); end $$;
create or replace function public.club_logout(token text, ep text default null) returns void language sql security definer set search_path='' as $$
  delete from club.subs where endpoint=ep and member=club.who(token); delete from club.sessions where token_hash=club.h(token) $$;

-- 바뀐 번호: 무엇이든 바뀌면 하나 올라가요. 앱은 5초마다 이 번호만 묻고, 달라졌을 때만 전체를 새로 받아요
create table if not exists club.rev(id int primary key default 1 check(id=1), n bigint not null default 1, tx bigint not null default 0); alter table club.rev enable row level security;
insert into club.rev(id) values(1) on conflict do nothing;
create or replace function club.bump() returns trigger language plpgsql security definer set search_path='' as $$ begin
  update club.rev set n=n+1,tx=txid_current() where id=1 and tx<>txid_current(); return null; end $$; -- 저장이 끝나는 순간에 한 번만 (먼저 올리면 옛 내용을 받아 가요)
do $$ declare t text; c text; begin
  foreach t in array array['members','matches','votes','tactics','views','rules','fines','dues','asks','posts','replies','says','foes','settings','subs'] loop
    c:=case t when 'members' then $q$(to_jsonb(old)-'{seen_at,tries,locked_until}'::text[]) is distinct from (to_jsonb(new)-'{seen_at,tries,locked_until}'::text[])$q$ when 'settings' then 'old.cfg is distinct from new.cfg'
      when 'views' then 'old.done_at is distinct from new.done_at' when 'foes' then 'old.en is distinct from new.en or (old.logo is null)<>(new.logo is null)' when 'subs' then 'old.member is distinct from new.member' else 'old is distinct from new' end;
    execute format('drop trigger if exists rev_row on club.%I',t); execute format('drop trigger if exists rev_upd on club.%I',t);
    execute format('create constraint trigger rev_row after insert or delete on club.%I deferrable initially deferred for each row execute function club.bump()',t);
    execute format('create constraint trigger rev_upd after update on club.%I deferrable initially deferred for each row when (%s) execute function club.bump()',t,c);
  end loop; end $$;
create or replace function club.stamp(me text) returns text language sql stable security definer set search_path='' as $$ select r.n||'.'||coalesce((select max(id)||'.'||count(*) filter(where read_at is null) from club.notifs where member=me),'') from club.rev r where r.id=1 $$;
create or replace function public.club_rev(token text, admin text) returns jsonb language plpgsql stable security definer set search_path='' as $$ declare me text:=club.who(token); begin
  if me is null and not club.is_admin(admin) then raise exception 'LOGIN'; end if; return to_jsonb(club.stamp(me)); end $$;
create or replace function public.club_state(token text, admin text) returns jsonb language plpgsql security definer set search_path='' as $$
declare me text:=club.who(token); ad boolean:=club.is_admin(admin); ky boolean:=club.is_key(admin); begin
  if me is null and not ad then raise exception 'LOGIN'; end if;
  if me is not null then update club.members set seen_at=now(),officer=officer or ky where name=me; end if;
  return jsonb_build_object('rev',club.stamp(me),'me',me,'admin',ad,'key',ky,'cfg',club.conf(),'vapid',(select vapid->>'pub' from club.settings),'subs',(select coalesce(jsonb_agg(right(s.endpoint,24)),'[]') from club.subs s where s.member=me),
    'members',(select coalesce(jsonb_agg(jsonb_build_object('name',m.name,'active',m.active,'officer',m.appointed,'skip',m.skip,'profile',m.profile,'claimed',m.pin_hash is not null,'push',case when ad or m.name=me then exists(select 1 from club.subs s where s.member=m.name) end,'points',case when ad or m.name=me then club.points(m.name) end) order by m.name),'[]') from club.members m),
    'matches',(select coalesce(jsonb_agg(to_jsonb(x)-'img'-case when ad or x.lineup ? 'pub' then '' else 'lineup' end||jsonb_build_object('hasImg',x.img is not null,'votes',(select coalesce(jsonb_object_agg(v.member,jsonb_build_object('c',v.choice,'r',v.reason,'at',v.at,'late',v.late)),'{}') from club.votes v where v.match=x.id)) order by x.kickoff desc),'[]') from (select * from club.matches order by kickoff desc limit 200) x),
    'tactics',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'match',t.match,'title',t.title,'secs',t.secs,'published_at',t.published_at,'due_at',t.due_at,'closed',t.closed,'meta',t.meta,
        'views',(select coalesce(jsonb_object_agg(w.member,jsonb_build_object('pct',w.pct,'done',w.done_at)),'{}') from club.views w where w.tactic=t.id and (ad or w.member=me))) order by t.updated_at desc),'[]') from (select * from club.tactics where ad or published_at is not null order by updated_at desc limit 40) t),
    'rules',(select coalesce(jsonb_agg(to_jsonb(r) order by r.ord),'[]') from club.rules r),
    'ruleLog',(select coalesce(jsonb_agg(to_jsonb(l) order by l.id desc),'[]') from (select * from club.rule_log order by id desc limit 60) l),
    'fines',(select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at desc),'[]') from (select * from club.fines where ad or member=me order by created_at desc limit 300) f),
    'asks',(select coalesce(jsonb_agg(to_jsonb(q)-'reminded' order by q.created_at desc),'[]') from (select * from club.asks where status<>'cancel' and (ad or member=me) order by created_at desc limit 200) q),
    'posts',(select coalesce(jsonb_agg(club.post_view(x.p,me,ad) order by (x.p).created_at desc),'[]') from (select p from club.posts p where ad or p.who is null or p.who ? me order by p.created_at desc limit 60) x),
    'says',(select coalesce(jsonb_agg(jsonb_build_object('id',y.id,'m',y.match,'p',y.post,'who',y.member,'text',y.body,'at',y.at) order by y.id),'[]') from (select c.* from club.says c left join club.posts p on p.id=c.post where ad or c.match is not null or p.who is null or p.who ? me order by c.id desc limit 600) y),
    'foes',(select coalesce(jsonb_object_agg(f.name,jsonb_build_object('en',f.en,'has',f.logo is not null)),'{}') from club.foes f),
    'dues',(select coalesce(jsonb_agg(to_jsonb(q) order by q.month,q.member),'[]') from (select * from club.dues where ky or member=me) q),
    'care',case when ad then (select jsonb_build_object('checked_at',s.checked_at,'checked_by',s.checked_by,'ledger_at',s.ledger_at,'tick_at',s.tick_at,'officers',(select coalesce(jsonb_agg(name order by name),'[]') from club.members where active and (officer or appointed)),
        'sent',(select count(*) from club.notifs where push='sent' and created_at>now()-interval '7 days'),'lost',(select count(*) from club.notifs where push in('failed','nosub') and created_at>now()-interval '7 days')) from club.settings s where s.id=1) end,
    'inbox',(select coalesce(jsonb_agg(to_jsonb(n)-'push_at' order by n.id desc),'[]') from (select * from club.notifs where member=me order by id desc limit 60) n)); end $$;

-- 나중에 참석으로 바뀐 사람에게도 이미 올라온 전술을 알려요
create or replace function club.tactic_late(me text, m uuid) returns void language plpgsql security definer set search_path='' as $$ declare t record; begin
  if not exists(select 1 from club.notifs k join club.tactics a on a.match=m and a.published_at<=k.created_at and not a.closed where k.member=me and k.match=m and k.kind='tactic') then
    select count(*) n,(array_agg(id order by published_at,title))[1] id,min(due_at) due into t from club.tactics where match=m and published_at is not null and not closed;
    if t.n>0 then perform club.tell(me,'tactic','전술 영상이 올라와 있어요','영상 '||t.n||'개 · '||club.when_ko(t.due)||'까지 봐주세요.','#play/'||t.id,m,t.id); perform club.kick(); end if; end if; end $$;
create or replace function public.club_vote(token text, m uuid, choice text, reason text default '') returns void language plpgsql security definer set search_path='' as $$
declare me text:=club.need_member(token); x club.matches; begin perform club.not_rest(me);
  select * into x from club.matches where id=m and not cancelled; if not found then raise exception 'NONE'; end if;
  if x.kickoff<=now() then raise exception 'CLOSED'; end if;
  if now()>x.deadline and exists(select 1 from club.votes v where v.match=m and v.member=me and v.choice<>club_vote.choice) then raise exception 'LATE'; end if;
  update club.asks set status='cancel',decided_at=now() where member=me and match=m and fine is null and status='open';
  insert into club.votes as o(match,member,choice,reason,late) values(m,me,club_vote.choice,left(coalesce(club_vote.reason,''),200),now()>x.deadline)
    on conflict(match,member) do update set choice=excluded.choice,reason=excluded.reason,at=now(),late=o.late or (excluded.late and o.choice<>excluded.choice);
  update club.notifs set read_at=now() where member=me and match=m and kind in('vote','nudge','sched') and read_at is null;
  if club_vote.choice='yes' then perform club.tactic_late(me,m); end if; end $$;

-- 사유 보내기. m이 있으면 참석 변경(want yes/no), f가 있으면 벌금 면제 요청
create or replace function public.club_ask(token text, reason text, m uuid default null, want text default null, f uuid default null) returns uuid language plpgsql security definer set search_path='' as $$
declare me text:=club.need_member(token); x club.matches; z club.fines; r text:=left(trim(coalesce(reason,'')),200); i uuid; begin
  if length(r)<2 then raise exception 'REASON'; end if;
  if f is not null then
    select * into z from club.fines where id=f and member=me and status='due' and claimed_at is null; if not found then raise exception 'NONE'; end if;
    if (select count(*) from club.asks a where a.fine=f and a.status='no')>=2 then raise exception 'ASKED'; end if;
    insert into club.asks(member,match,fine,want,reason) values(me,z.match,f,'waive',r) on conflict do nothing returning id into i;
    if i is null then raise exception 'OPEN'; end if;
    perform club.tell_officers('ask','벌금 사유를 확인해 주세요',me||' · '||z.reason,'#care');
  else
    select * into x from club.matches where id=m and not cancelled; if not found then raise exception 'NONE'; end if;
    if want is null or want not in('yes','no') or now()<=x.deadline or not exists(select 1 from club.votes v where v.match=m and v.member=me and v.choice<>want) then raise exception 'BAD'; end if;
    if (x.kickoff+case when want='no' then interval '24 hours' else interval '0' end)<=now() then raise exception 'CLOSED'; end if;
    if (select count(*) from club.asks a where a.member=me and a.match=m and a.fine is null and a.status='no')>=2 then raise exception 'ASKED'; end if;
    insert into club.asks(member,match,want,reason) values(me,m,want,r) on conflict do nothing returning id into i;
    if i is null then raise exception 'OPEN'; end if;
    perform club.tell_officers('ask','참석 변경 요청이 왔어요',me||' · '||club.when_ko(x.kickoff)||' 시합 '||case when want='yes' then '불참에서 참석으로' else '참석에서 불참으로' end,'#care');
  end if; perform club.kick(); return i; end $$;
create or replace function public.club_ask_cancel(token text, a uuid) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); begin
  update club.asks set status='cancel',decided_at=now() where id=a and member=me and status='open'; if not found then raise exception 'NONE'; end if; end $$;
-- 임원: 승인하면 투표나 벌금이 바로 바뀌고, 거절하면 그대로 남아요. 어느 쪽이든 본인에게 알려요
create or replace function public.club_ask_set(admin text, a uuid, yes boolean, n text default '', token text default '') returns void language plpgsql security definer set search_path='' as $$
declare q club.asks; x club.matches; z club.fines; what text; begin perform club.need_admin(admin);
  select * into q from club.asks where id=a and status='open' for update; if not found then raise exception 'NONE'; end if;
  if q.match is not null then select * into x from club.matches where id=q.match for update; end if;
  if yes and q.want='yes' and x.kickoff<=now() then raise exception 'CLOSED'; end if;
  update club.asks set status=case when yes then 'ok' else 'no' end,note=left(coalesce(n,''),80),decided_by=club.who(token),decided_at=now() where id=a;
  if q.want='waive' then
    select * into z from club.fines where id=q.fine; what:=z.reason;
    if yes then update club.fines set status='waived',note='사유 인정',claimed_at=null,settled_at=now() where id=q.fine;
      if z.kind='noshow' and q.match is not null then update club.matches set attend=attend||jsonb_build_object(q.member,'excused') where id=q.match; end if; end if;
  else
    what:=club.when_ko(x.kickoff)||' 시합 '||case when q.want='yes' then '참석' else '불참' end||'으로 변경';
    if yes then
      insert into club.votes(match,member,choice,late) values(q.match,q.member,q.want,true) on conflict(match,member) do update set choice=excluded.choice,reason='',at=now(),late=true;
      if q.want='yes' then perform club.tactic_late(q.member,q.match);
      else update club.fines set status='waived',note='사유 인정',claimed_at=null,settled_at=now() where member=q.member and match=q.match and kind in('late','noshow','tacticMiss') and status in('due','hold');
        if x.attend->>q.member in('late','noshow') then update club.matches set attend=attend||jsonb_build_object(q.member,'excused') where id=q.match; end if; end if; end if; end if;
  perform club.tell(q.member,'askdone',case when yes then '요청이 승인됐어요' else '요청이 승인되지 않았어요' end,what||coalesce(' · '||nullif(left(coalesce(n,''),80),''),''),case when q.want='waive' then '#fines' else '#match/'||q.match end,q.match);
  perform club.kick(); end $$;
-- 임원이 누르면 아직 영상을 다 안 본 사람에게 한 번 더 (30분에 한 번)
create or replace function public.club_tactic_remind(admin text, m uuid) returns int language plpgsql security definer set search_path='' as $$ declare n int; begin perform club.need_admin(admin);
  insert into club.notifs(member,kind,title,body,url,match,tactic)
    select v.member,'tactic','전술 영상을 아직 안 봤어요',count(*)||'개 남음 · '||club.when_ko(min(t.due_at))||'까지 봐주세요.','#play/'||(array_agg(t.id order by t.published_at,t.title))[1],m,(array_agg(t.id order by t.published_at,t.title))[1]
    from club.squad(m) v(member) join club.tactics t on t.match=m and t.published_at is not null and not t.closed and not exists(select 1 from club.views w where w.tactic=t.id and w.member=v.member and w.done_at is not null)
    where not exists(select 1 from club.notifs k where k.member=v.member and k.match=m and k.kind='tactic' and k.created_at>now()-interval '30 minutes') group by v.member;
  get diagnostics n=row_count; perform club.kick(); return n; end $$;
-- 벌금을 따로 처리했으면 남은 요청도 같이 닫아요
create or replace function club.fine_closed() returns trigger language plpgsql security definer set search_path='' as $$ begin
  if new.status in('paid','waived') and old.status<>new.status then update club.asks set status=case when new.status='waived' then 'ok' else 'cancel' end,decided_at=now() where fine=new.id and status='open'; end if; return new; end $$;
drop trigger if exists fine_closed on club.fines;
create trigger fine_closed after update of status on club.fines for each row execute function club.fine_closed();

create or replace function public.club_plan(deadline timestamptz, kickoff timestamptz) returns jsonb language sql stable security definer set search_path='' as $$ select to_jsonb(club.plan(deadline,kickoff)) $$;
create or replace function public.club_match_save(admin text, d jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare i uuid:=nullif(d->>'id','')::uuid; ko timestamptz:=(d->>'kickoff')::timestamptz; dl timestamptz:=(d->>'deadline')::timestamptz; p timestamptz[]; o club.matches; nt boolean:=coalesce((d->>'notice')::boolean,false); begin
  perform club.need_admin(admin); if nt then dl:=ko; end if; -- 일정만 공지: 시작할 때까지 답을 바꿀 수 있고 독려와 벌금이 없어요
  if ko is null or dl is null or not nt and dl>ko-interval '4 hours' then raise exception 'DEADLINE'; end if;
  if length(coalesce(d->>'img',''))>900000 then raise exception 'BIG'; end if;
  p:=case when nt then array[ko,ko,ko,ko] else club.plan(dl,ko) end;
  if i is null then
    if ko<=now() then raise exception 'PAST'; end if;
    insert into club.matches(kickoff,opponent,memo,venue,img,deadline,nudges,fine_at,notice,fined) values(ko,coalesce(d->>'opponent',''),coalesce(d->>'memo',''),coalesce(d->'venue','{}'),d->>'img',dl,case when nt then '{}' else p[1:3] end,p[4],nt,nt) returning * into o; i:=o.id;
    if nt then perform club.match_say(o,'all',o.memo); else insert into club.notifs(member,kind,title,body,url,match) select name,'vote','새 시합 투표',club.when_ko(ko)||case when d->>'opponent'<>'' then ' vs '||(d->>'opponent') else '' end||coalesce(' · '||nullif(d->'venue'->>'name',''),'')||' · '||case when club.skips(name,ko) then '쉬는 달이라 답하지 않아도 돼요.' else club.when_ko(dl)||'까지 투표해 주세요.' end,'#match/'||i,i from club.members where active; end if;
  else
    select * into o from club.matches where id=i for update; if not found then raise exception 'NONE'; end if;
    update club.matches set kickoff=ko,opponent=coalesce(d->>'opponent',''),memo=coalesce(d->>'memo',''),venue=coalesce(d->'venue','{}'),img=case when d?'img' then d->>'img' else img end where id=i;
    if nt or o.notice then update club.matches set notice=nt,deadline=dl,nudges=case when nt then '{}' else p[1:3] end,fine_at=p[4],nudged=0,fined=nt where id=i; delete from club.notifs where match=i and kind='nudge'; -- 투표 받기와 일정만 공지는 서로 바꿀 수 있어요
    elsif o.deadline<>dl or o.kickoff<>ko then
      if not o.fined then update club.matches set deadline=dl,nudges=p[1:3],fine_at=p[4],nudged=case when dl>now() then 0 else nudged end where id=i; end if;
      if dl>now() and o.nudged>0 then delete from club.notifs where match=i and kind='nudge'; end if; end if;
    if o.notice and not nt then insert into club.notifs(member,kind,title,body,url,match) select name,'vote','시합 투표가 열렸어요',club.when_ko(ko)||' 시합 · '||case when club.skips(name,ko) then '쉬는 달이라 답하지 않아도 돼요.' else club.when_ko(dl)||'까지 투표해 주세요.' end,'#match/'||i,i from club.members m where active and not exists(select 1 from club.votes v where v.match=i and v.member=m.name); end if;
    if o.kickoff<>ko or o.venue->>'name' is distinct from d->'venue'->>'name' then
      insert into club.notifs(member,kind,title,body,url,match) select name,'vote','시합 일정이 바뀌었어요',club.when_ko(ko)||coalesce(' · '||nullif(d->'venue'->>'name',''),'')||' · 참석 여부를 다시 확인해 주세요.','#match/'||i,i from club.members where active or nt and not gone; end if;
  end if; perform club.kick(); return i; end $$;
create or replace function public.club_match_tell(admin text, m uuid, to_ text default 'all', msg text default '') returns int language plpgsql security definer set search_path='' as $$
declare x club.matches; n int; begin perform club.need_admin(admin); select * into x from club.matches where id=m and not cancelled for update; if not found then raise exception 'NONE'; end if;
  if x.kickoff<=now() then raise exception 'CLOSED'; end if; if to_ is null or to_ not in('all','yes','wait') then raise exception 'BAD'; end if;
  n:=club.match_say(x,to_,msg); perform club.kick(); return n; end $$;
-- 취소: 이유와 함께 알려요. 이미 시각이 지난 시합(안 한 시합)은 조용히 정리만 해요
drop function if exists public.club_match_cancel(text,uuid);
create or replace function public.club_match_cancel(admin text, m uuid, why text default '') returns int language plpgsql security definer set search_path='' as $$
declare x club.matches; n int:=0; w text:=left(btrim(regexp_replace(coalesce(why,''),'\s+',' ','g')),200); begin perform club.need_admin(admin);
  select * into x from club.matches where id=m and not cancelled for update; if not found then return 0; end if; if x.result is not null then raise exception 'RESULT'; end if;
  update club.matches set cancelled=true,cancel_why=w where id=m; update club.asks set status='cancel',decided_at=now() where match=m and fine is null and status='open';
  update club.notifs set read_at=now() where match=m and read_at is null and kind in('vote','sched','nudge','tactic'); -- 답해 달라는 옛 소식은 정리
  if x.kickoff>now() then insert into club.notifs(member,kind,title,body,url,match) select name,'vote','시합이 취소됐어요',club.when_ko(x.kickoff)||case when x.opponent<>'' then ' vs '||x.opponent else ' 시합' end||case when w<>'' then ' · '||w else ' · 이번 시합은 하지 않아요.' end,'#match/'||m,m from club.members where not gone and (active or x.notice);
    get diagnostics n=row_count; perform club.kick(); end if; return n; end $$;
-- 취소 되돌리기: 쉬는 동안 지나간 마감으로는 벌금을 붙이지 않아요
create or replace function public.club_match_reopen(admin text, m uuid) returns int language plpgsql security definer set search_path='' as $$
declare x club.matches; n int:=0; begin perform club.need_admin(admin); select * into x from club.matches where id=m and cancelled for update; if not found then return 0; end if;
  update club.matches set cancelled=false,cancel_why='',fined=fined or deadline<=now() where id=m; update club.tactics set closed=true where match=m and not closed and due_at<=now();
  if x.kickoff>now() then insert into club.notifs(member,kind,title,body,url,match) select name,'vote','취소했던 시합을 다시 해요',concat_ws(' · ',club.when_ko(x.kickoff),nullif(x.venue->>'name',''),case when x.opponent<>'' then 'vs '||x.opponent end)||' · 참석 여부를 다시 확인해 주세요.','#match/'||m,m from club.members where not gone and (active or x.notice);
    get diagnostics n=row_count; perform club.kick(); end if; return n; end $$;
-- 결과를 처음 저장하면 쉬는 선수까지 모두에게 알려요. 고칠 때는 tell이 true일 때만 다시 알려요
drop function if exists public.club_result(text,uuid,jsonb);
create or replace function public.club_result(admin text, m uuid, d jsonb, tell boolean default null) returns void language plpgsql security definer set search_path='' as $$ declare x club.matches; u int:=(d->>'us')::int; t int:=(d->>'them')::int; begin perform club.need_admin(admin);
  if pg_column_size(d)>8000 then raise exception 'BIG'; end if;
  select * into x from club.matches where id=m for update; if not found then raise exception 'NONE'; end if; update club.matches set result=d where id=m;
  if coalesce(tell,not x.result_told) and u is not null and t is not null and not x.cancelled and x.kickoff<=now() then
    update club.matches set result_told=true where id=m;
    insert into club.notifs(member,kind,title,body,url,match) select name,'result',case when x.result_told then '경기 결과를 고쳤어요' else '경기 결과가 나왔어요' end,
      concat_ws(' · ','하나해FC '||u||' - '||t||coalesce(' '||nullif(x.opponent,''),''),case when u>t then '승리' when u=t then '무승부' else '패배' end,'MOM '||nullif(d->>'mom',''))||'. 눌러서 확인해 주세요.','#result/'||m,m from club.members where not gone;
    perform club.kick(); end if; end $$;
create or replace function public.club_foe(token text, admin text, n text) returns text language plpgsql stable security definer set search_path='' as $$ begin
  if club.who(token) is null and not club.is_admin(admin) then raise exception 'LOGIN'; end if; return (select logo from club.foes where name=n); end $$;
create or replace function public.club_foe_set(admin text, n text, d jsonb) returns void language plpgsql security definer set search_path='' as $$ declare l text:=nullif(d->>'logo',''); begin perform club.need_admin(admin);
  if length(coalesce(n,'')) not between 1 and 40 then raise exception 'NONE'; end if; if length(l)>150000 then raise exception 'BIG'; end if; if l !~ '^data:image/(webp|png|jpeg);base64,[A-Za-z0-9+/=]+$' then raise exception 'IMG'; end if;
  insert into club.foes as o(name,en,logo) values(n,left(trim(coalesce(d->>'en','')),40),l) on conflict(name) do update set en=case when d ? 'en' then excluded.en else o.en end,logo=case when d ? 'logo' then excluded.logo else o.logo end,updated_at=now(); end $$;
create or replace function public.club_match_img(token text, admin text, m uuid) returns text language plpgsql stable security definer set search_path='' as $$ begin
  if club.who(token) is null and not club.is_admin(admin) then raise exception 'LOGIN'; end if; return (select img from club.matches where id=m); end $$;
-- 출석 체크: {"이름":"ok|late|noshow"}. 지각·무단 불참은 벌금으로, 고치면 아직 안 낸 건 지워요
create or replace function public.club_attend(admin text, m uuid, d jsonb) returns void language plpgsql security definer set search_path='' as $$
declare x club.matches; k text; v text; begin perform club.need_admin(admin);
  select * into x from club.matches where id=m for update; if not found then raise exception 'NONE'; end if;
  for k,v in select * from jsonb_each_text(d) loop
    if not exists(select 1 from club.members where name=k) or v not in('ok','late','noshow') then raise exception 'BAD'; end if;
    delete from club.fines where member=k and match=m and kind in('late','noshow') and kind<>v and status in('due','hold');
    if v<>'ok' then perform club.fine(k,m,v,club.when_ko(x.kickoff)||case when v='late' then ' 시합 지각' else ' 시합 무단 불참' end,true); end if;
  end loop; update club.matches set attend=attend||d where id=m; perform club.kick(); end $$;

create or replace function public.club_tactic_save(admin text, d jsonb) returns uuid language plpgsql security definer set search_path='' as $$
declare i uuid:=nullif(d->>'id','')::uuid; begin perform club.need_admin(admin);
  if pg_column_size(d)>300000 then raise exception 'BIG'; end if;
  if i is null then insert into club.tactics(match,title,scene,secs,meta) values((d->>'match')::uuid,d->>'title',d->'scene',(d->>'secs')::numeric,coalesce(d->'meta','{}')) returning id into i;
  else update club.tactics set title=d->>'title',scene=d->'scene',secs=(d->>'secs')::numeric,meta=coalesce(d->'meta',meta),updated_at=now() where id=i; end if; return i; end $$;
drop function if exists public.club_tactic_publish(text,uuid,timestamptz);
create or replace function public.club_tactic_publish(admin text, ts uuid[], due timestamptz) returns int language plpgsql security definer set search_path='' as $$
declare mt uuid; k int; n int; names text; begin perform club.need_admin(admin);
  perform 1 from club.tactics where id=any(ts) for update; select count(*),count(distinct match),string_agg(title,', ' order by title),min(match::text)::uuid into k,n,names,mt from club.tactics where id=any(ts);
  if k=0 or n<>1 then raise exception 'NONE'; end if; if due<=now()+interval '30 minutes' then raise exception 'DUE'; end if;
  delete from club.views where tactic=any(ts); -- 다시 올리면 새 영상이라 시청 기록도 새로
  update club.tactics set published_at=now(),due_at=due,reminded=false,closed=false where id=any(ts);
  insert into club.notifs(member,kind,title,body,url,match,tactic) select v.member,'tactic',case when k>1 then '전술 영상 '||k||'개가 올라왔어요' else '전술 영상이 올라왔어요' end,left(names,120)||' · '||club.when_ko(due)||'까지 봐주세요.','#play/'||ts[1],mt,ts[1] from club.squad(mt) v(member);
  get diagnostics n=row_count; perform club.kick(); return n; end $$;
create or replace function public.club_lineup(admin text, m uuid, d jsonb, tell boolean default false) returns int language plpgsql security definer set search_path='' as $$
declare x club.matches; n int:=0; begin perform club.need_admin(admin); select * into x from club.matches where id=m and not cancelled for update; if not found then raise exception 'NONE'; end if;
  if pg_column_size(d)>20000 or jsonb_typeof(d->'q') is distinct from 'array' or jsonb_array_length(d->'q') not between 1 and 6 then raise exception 'BAD'; end if;
  update club.matches set lineup=(d-'pub')||case when tell or x.lineup ? 'pub' then jsonb_build_object('pub',now()) else '{}' end where id=m;
  if tell then insert into club.notifs(member,kind,title,body,url,match)
    select v.member,'lineup','쿼터별 라인업이 나왔어요',club.when_ko(x.kickoff)||' · '||coalesce((select string_agg(o::text,'·' order by o)||'쿼터에 뛰어요.' from jsonb_array_elements(d->'q') with ordinality e(q,o) where q->'p' ? v.member),'아직 배정된 쿼터가 없어요.'),'#lineup/'||m,m
      from club.squad(m) v(member); get diagnostics n=row_count; perform club.kick(); end if; return n; end $$;
create or replace function public.club_tactic_del(admin text, t uuid) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin); delete from club.tactics where id=t; end $$;
create or replace function public.club_scene(token text, admin text, t uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$ begin
  if club.who(token) is null and not club.is_admin(admin) then raise exception 'LOGIN'; end if;
  return (select jsonb_build_object('scene',scene,'img',m.img) from club.tactics x join club.matches m on m.id=x.match where x.id=t and (x.published_at is not null or club.is_admin(admin))); end $$;
-- 시청 기록: 뒤로는 안 줄고, 영상 길이만큼 시간이 지나야 '다 봄'이 돼요
create or replace function public.club_view(token text, t uuid, pct int) returns boolean language plpgsql security definer set search_path='' as $$
declare me text:=club.need_member(token); w club.views; s numeric; begin
  select secs into s from club.tactics where id=t and published_at is not null; if not found then raise exception 'NONE'; end if;
  insert into club.views(tactic,member,pct) values(t,me,0) on conflict do nothing;
  update club.views v set pct=greatest(v.pct,least(100,greatest(0,club_view.pct))), done_at=coalesce(v.done_at,case when club_view.pct>=95 and now()-v.started_at>=make_interval(secs=>(s*0.8)::float8) then now() end) where v.tactic=t and v.member=me returning * into w;
  if w.done_at is not null then update club.notifs set read_at=now() where member=me and tactic=t and read_at is null; end if;
  return w.done_at is not null; end $$;

create or replace function public.club_rule_save(admin text, d jsonb, tell boolean default false) returns uuid language plpgsql security definer set search_path='' as $$
declare i uuid:=nullif(d->>'id','')::uuid; o club.rules; begin perform club.need_admin(admin);
  if coalesce(trim(d->>'title'),'')='' then raise exception 'TITLE'; end if;
  if i is null then insert into club.rules(ord,title,body) values(coalesce((d->>'ord')::numeric,(select coalesce(max(ord),0)+1 from club.rules)),d->>'title',coalesce(d->>'body','')) returning id into i;
    insert into club.rule_log(rule,act,title,body) values(i,'add',d->>'title',coalesce(d->>'body',''));
  else select * into o from club.rules where id=i for update; if not found then raise exception 'NONE'; end if;
    if o.title<>d->>'title' or o.body<>coalesce(d->>'body','') then insert into club.rule_log(rule,act,title,body) values(i,'edit',o.title,o.body); end if;
    update club.rules set title=d->>'title',body=coalesce(d->>'body',''),ord=coalesce((d->>'ord')::numeric,ord),updated_at=case when o.title<>d->>'title' or o.body<>coalesce(d->>'body','') then now() else updated_at end where id=i; end if;
  if tell then insert into club.notifs(member,kind,title,body,url) select name,'rule','회칙이 바뀌었어요',d->>'title','#rules' from club.members where not gone; perform club.kick(); end if; return i; end $$;
create or replace function public.club_rule_del(admin text, r uuid) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin);
  insert into club.rule_log(rule,act,title,body) select id,'del',title,body from club.rules where id=r; delete from club.rules where id=r; end $$;

create or replace function public.club_fine_set(admin text, f uuid, st text, n text default null) returns void language plpgsql security definer set search_path='' as $$ declare o club.fines; begin perform club.need_admin(admin);
  select * into o from club.fines where id=f for update; if not found then raise exception 'NONE'; end if;
  update club.fines set status=st,note=coalesce(n,case when o.status='hold' then '' else note end),settled_at=case when st in('paid','waived') then now() end,claimed_at=null,reminded_at=case when st='due' then now() end where id=f;
  if o.status in('due','hold') and st='paid' and o.amount>0 then perform club.tell(o.member,'finepaid','벌금 납부를 확인했어요',to_char(o.amount,'FM999,999,999')||'원 · '||o.reason,'#fines',o.match);
  elsif o.status in('due','hold') and st='waived' then perform club.tell(o.member,'finepaid','벌금이 면제됐어요',o.reason,'#fines',o.match);
  elsif o.status='due' and st='due' and o.claimed_at is not null then perform club.tell(o.member,'finedue','입금이 확인되지 않아요',to_char(o.amount,'FM999,999,999')||'원 · '||coalesce(nullif(n,''),'보낸 날짜와 이름을 임원에게 알려주세요.'),'#fines',o.match); end if;
  perform club.kick(); end $$;
-- 회원: 냈어요 / 취소. 승인은 임원만 해요
create or replace function public.club_fine_claim(token text, fs uuid[], is_on boolean) returns int language plpgsql security definer set search_path='' as $$
declare me text:=club.need_member(token); n int; a int; begin
  with u as (update club.fines set claimed_at=case when is_on then now() end where id=any(fs) and member=me and status='due' and amount>0 and (claimed_at is null)=is_on returning amount) select count(*),coalesce(sum(amount),0) into n,a from u;
  if n>0 and is_on then insert into club.notifs(member,kind,title,body,url) select name,'claim','벌금 납부를 확인해 주세요',me||' · '||to_char(a,'FM999,999,999')||'원','#fines' from club.members where active and (officer or appointed); perform club.kick(); end if; return n; end $$;
create or replace function public.club_fine_add(admin text, who text, amount int, points int, reason text) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin);
  if coalesce(trim(reason),'')='' or amount<0 or points<0 then raise exception 'BAD'; end if;
  insert into club.fines(member,kind,amount,points,reason) values(who,'manual',amount,points,reason); perform club.kick(); end $$;
create or replace function public.club_cfg(admin text, d jsonb) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin); update club.settings set cfg=cfg||d where id=1;
  -- 독려 간격을 바꾸면 투표가 아직 안 끝난 시합의 일정도 다시 잡아요
  if d?|array['gapHours','quietFrom','quietTo'] then update club.matches m set nudges=x.p[1:3],fine_at=x.p[4] from (select id,club.plan(deadline,kickoff) p from club.matches where not cancelled and not fined and nudged=0 and deadline>now()) x where m.id=x.id; end if; end $$;
-- 장부 명단에서 빠진 사람은 기록을 남기고 쉬게만 해요
create or replace function public.club_members(admin text, d jsonb) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_key(admin);
  if jsonb_array_length(d)<1 then raise exception 'BAD'; end if;
  insert into club.members(name,active) select x->>'name',coalesce((x->>'active')::boolean,true) from jsonb_array_elements(d) x on conflict(name) do update set active=excluded.active,gone=false,appointed=members.appointed and excluded.active;
  update club.members m set skip=x->'skip' from jsonb_array_elements(d) x where m.name=x->>'name' and jsonb_typeof(x->'skip')='array' and m.skip<>x->'skip'; -- 옛 화면은 skip을 안 보내요. 그때는 그대로 둬요
  update club.members set active=false,gone=true,appointed=false where name not in(select x->>'name' from jsonb_array_elements(d) x); end $$;
create or replace function public.club_profile(admin text, who text, d jsonb) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin);
  if jsonb_typeof(d)<>'object' or length(d::text)>1000 then raise exception 'BAD'; end if;
  update club.members set profile=d where name=who; if not found then raise exception 'NONE'; end if; end $$;
create or replace function public.club_pin_reset(admin text, who text) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_key(admin);
  update club.members set pin_hash=null,tries=0,locked_until=null,appointed=false where name=who; delete from club.sessions where member=who; delete from club.subs where member=who; end $$;
-- 임원 지정과 빼기. 이미 번호를 정하고 들어온 사람만 지정할 수 있어요
create or replace function public.club_appoint(admin text, who text, is_on boolean) returns void language plpgsql security definer set search_path='' as $$ declare m club.members; begin perform club.need_key(admin);
  select * into m from club.members where name=who and active for update; if not found then raise exception 'NONE'; end if;
  if is_on and m.pin_hash is null then raise exception 'JOIN'; end if;
  if m.appointed=is_on then return; end if; update club.members set appointed=is_on where name=who;
  if is_on then perform club.tell(who,'officer','임원이 되었어요','이제 시합 등록, 투표, 벌금 확인을 할 수 있어요.','#care'); perform club.kick(); end if; end $$;

create or replace function public.club_sub(token text, d jsonb) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); begin
  if coalesce(d->>'endpoint','') !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|push\.apple\.com|mozilla\.com|windows\.com)/' then raise exception 'BAD'; end if; -- 알려진 푸시 서버로만 보내요
  insert into club.subs(endpoint,member,p256dh,auth) values(d->>'endpoint',me,d->'keys'->>'p256dh',d->'keys'->>'auth') on conflict(endpoint) do update set member=me,p256dh=excluded.p256dh,auth=excluded.auth;
  insert into club.replies(post,member) select id,me from club.posts where auto='push' and closed_at is null and (who is null or who ? me) on conflict do nothing; end $$;
create or replace function public.club_test(token text) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); begin
  if (select count(*) from club.notifs where member=me and kind='test' and created_at>now()-interval '1 hour')>=5 then raise exception 'MANY'; end if;
  perform club.tell(me,'test','알림이 잘 와요','이제 투표, 전술 영상, 벌금 알림이 이 폰으로 와요.','#home'); perform club.kick(); end $$;
create or replace function public.club_read(token text) returns void language sql security definer set search_path='' as $$ update club.notifs set read_at=now() where member=club.who(token) and read_at is null $$;

-- 할 일·자유 투표·공지 올리기와 고치기
create or replace function public.club_post_save(admin text, d jsonb, token text default '') returns uuid language plpgsql security definer set search_path='' as $$
declare i uuid:=nullif(d->>'id','')::uuid; k text:=d->>'kind'; tt text:=btrim(coalesce(d->>'title','')); u text:=btrim(coalesce(d->>'url','')); o jsonb:=coalesce(d->'opts','[]'); w jsonb:=nullif(d->'who','null'); du timestamptz:=nullif(d->>'due_at','')::timestamptz; ev int:=greatest(0,least(14,coalesce((d->>'every')::int,0))); p club.posts; begin
  perform club.need_admin(admin);
  if tt='' or length(tt)>60 then raise exception 'TITLE'; end if;
  if u<>'' and u !~* '^https?://[^[:space:]<>"]+$' then raise exception 'LINK'; end if;
  if i is not null then select * into p from club.posts where id=i for update; if not found then raise exception 'NONE'; end if; k:=p.kind; end if;
  if du is not null and du<now()+interval '10 minutes' and (i is null or p.due_at is distinct from du) then raise exception 'SOON'; end if;
  if k='poll' then if jsonb_array_length(o) not between 2 and 20 or exists(select 1 from jsonb_array_elements_text(o) x where btrim(x)='' or length(x)>40) then raise exception 'OPTS'; end if; else o:='[]'; end if;
  if w is not null and (jsonb_typeof(w)<>'array' or not exists(select 1 from club.members where active and w ? name)) then raise exception 'WHO'; end if;
  if i is not null then
    if p.opts<>o and exists(select 1 from club.replies where post=i) then raise exception 'VOTED'; end if;
    update club.posts set title=tt,body=left(coalesce(d->>'body',''),1000),url=u,opts=o,multi=coalesce((d->>'multi')::boolean,false),who=w,due_at=du,every=ev,late=false,next_at=case when closed_at is null then club.post_next(ev,du,now()) end where id=i; return i; end if;
  insert into club.posts(kind,title,body,url,opts,multi,secret,auto,who,due_at,every,next_at,created_by) values(k,tt,left(coalesce(d->>'body',''),1000),u,o,coalesce((d->>'multi')::boolean,false),k='poll' and coalesce((d->>'secret')::boolean,false),case when k='task' and d->>'auto'='push' then 'push' else '' end,w,du,ev,club.post_next(ev,du,now()),club.who(token)) returning * into p;
  if p.auto='push' then insert into club.replies(post,member) select p.id,x from club.post_who(p) x where exists(select 1 from club.subs s where s.member=x); end if;
  insert into club.notifs(member,kind,title,body,url) select x,'post',case k when 'task' then '할 일: ' when 'poll' then '투표: ' else '' end||tt,
    concat_ws(' · ',case when du is not null then club.when_ko(du)||'까지' end,case when k='note' then nullif(left(p.body,100),'') when k='poll' then '앱에서 골라주세요' else '했으면 했어요를 눌러주세요' end),'#post/'||p.id from (select club.post_left(p) union select name from club.members where k='note' and w is null and not active and not gone) z(x);
  perform club.kick(); return p.id; end $$;
create or replace function club.post_full(i uuid) returns void language plpgsql security definer set search_path='' as $$ declare p club.posts; begin
  select * into p from club.posts where id=i and closed_at is null and not full_told and kind<>'note'; if found and not exists(select 1 from club.post_left(p)) then
    update club.posts set full_told=true where id=i; perform club.tell_officers('post',case p.kind when 'task' then '모두 했어요: ' else '모두 투표했어요: ' end||p.title,'','#post/'||i); perform club.kick(); end if; end $$;
-- 했어요 / 고르기 / 읽었어요
-- 참석·불참 한마디. 투표는 그대로 두고 말만 바꿔요 (보낸 사유도 그대로)
create or replace function public.club_note(token text, m uuid, note text) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); begin
  if not exists(select 1 from club.matches where id=m and not cancelled) then raise exception 'NONE'; end if; if exists(select 1 from club.matches where id=m and kickoff<=now()) then raise exception 'CLOSED'; end if;
  update club.votes set reason=left(btrim(coalesce(note,'')),60) where match=m and member=me; if not found then raise exception 'NONE'; end if; end $$;
-- 댓글 달기. 공지·투표에 달린 댓글만 임원에게 알려요. 안 읽은 댓글 알림이 있으면 한 시간 안에는 또 보내지 않아요
create or replace function public.club_say(token text, body text, m uuid default null, p uuid default null) returns bigint language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); b text:=btrim(coalesce(body,'')); i bigint; o text; x club.posts; begin
  if b='' or char_length(b)>300 or (m is null)=(p is null) then raise exception 'SAY'; end if;
  if (select count(*) from club.says where member=me and at>now()-interval '1 minute')>=8 then raise exception 'SLOW'; end if;
  if m is not null then if not exists(select 1 from club.matches where id=m) then raise exception 'NONE'; end if;
  else select * into x from club.posts where id=p and (who is null or who ? me or exists(select 1 from club.members where name=me and (officer or appointed))); if not found then raise exception 'NONE'; end if; end if;
  insert into club.says(match,post,member,body) values(m,p,me,b) returning id into i;
  if p is not null then for o in select name from club.members where active and (officer or appointed) and name<>me loop
    if not exists(select 1 from club.notifs where member=o and kind='say' and url='#post/'||p and read_at is null and created_at>now()-interval '1 hour') then perform club.tell(o,'say','댓글: '||x.title,me||': '||left(b,80),'#post/'||p); end if; end loop; perform club.kick(); end if;
  return i; end $$;
-- 보고 있는 시합이나 글의 댓글만. 화면을 보는 동안 자주 부르니 가볍게
create or replace function public.club_says(token text, admin text, m uuid default null, p uuid default null) returns jsonb language plpgsql stable security definer set search_path='' as $$ declare me text:=club.who(token); ad boolean:=club.is_admin(admin); begin
  if me is null and not ad then raise exception 'LOGIN'; end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id',c.id,'m',c.match,'p',c.post,'who',c.member,'text',c.body,'at',c.at) order by c.id),'[]') from club.says c left join club.posts x on x.id=c.post where (c.match=m or c.post=p) and (ad or c.match is not null or x.who is null or x.who ? me)); end $$;
-- 내 댓글은 내가, 임원은 모두 지울 수 있어요
create or replace function public.club_unsay(token text, admin text, c bigint) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.who(token); y club.says; begin
  select * into y from club.says where id=c; if not found then return; end if; if y.member is distinct from me and not club.is_admin(admin) then raise exception 'ADMIN'; end if;
  delete from club.says where id=c; if y.post is not null then delete from club.notifs where kind='say' and url='#post/'||y.post and body=y.member||': '||left(y.body,80); end if; end $$;
create or replace function public.club_post_do(token text, p uuid, pick int[] default '{}', undo boolean default false) returns void language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); x club.posts; pk int[]; begin
  select * into x from club.posts where id=p and (who is null or who ? me); if not found then raise exception 'NONE'; end if; if x.kind<>'note' then perform club.not_rest(me); end if;
  if x.closed_at is not null or (x.kind='poll' and x.due_at<=now()) then if x.kind='note' then return; end if; raise exception 'ENDED'; end if;
  if undo then if x.kind<>'note' then delete from club.replies where post=p and member=me; end if; return; end if;
  if x.kind='poll' then select array_agg(distinct q order by q) into pk from unnest(pick) q; if pk is null or pk[1]<0 or pk[array_length(pk,1)]>=jsonb_array_length(x.opts) or (not x.multi and array_length(pk,1)<>1) then raise exception 'PICK'; end if; end if;
  insert into club.replies(post,member,pick) values(p,me,coalesce(pk,'{}')) on conflict(post,member) do update set pick=excluded.pick,at=case when x.kind='poll' then now() else replies.at end;
  update club.notifs set read_at=now() where member=me and url='#post/'||p and read_at is null; perform club.post_full(p); end $$;
create or replace function public.club_post_check(admin text, p uuid, who text, is_on boolean) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin);
  if not exists(select 1 from club.posts where id=p and kind='task') then raise exception 'NONE'; end if;
  if is_on then insert into club.replies(post,member,by_admin) values(p,who,true) on conflict do nothing; perform club.post_full(p); else delete from club.replies where post=p and member=who; end if; end $$;
create or replace function public.club_post_remind(admin text, p uuid) returns int language plpgsql security definer set search_path='' as $$ declare x club.posts; n int; begin perform club.need_admin(admin);
  select * into x from club.posts where id=p and closed_at is null; if not found then raise exception 'NONE'; end if; n:=club.post_nudge(x); perform club.kick(); return n; end $$;
create or replace function public.club_post_close(admin text, p uuid, is_on boolean) returns void language plpgsql security definer set search_path='' as $$ declare x club.posts; begin perform club.need_admin(admin);
  select * into x from club.posts where id=p; if not found then raise exception 'NONE'; end if;
  if is_on then perform club.post_end(x); perform club.kick(); else update club.posts set closed_at=null,due_at=case when due_at>now() then due_at end,next_at=club.post_next(every,case when due_at>now() then due_at end,now()) where id=p; end if; end $$;
create or replace function public.club_post_del(admin text, p uuid) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin); delete from club.posts where id=p; delete from club.notifs where url='#post/'||p; end $$;

-- 월 회비: 임원 폰이 장부를 보고 올려요. 예전 통장 기록을 가진 폰이 최신 내용을 덮지 못하게 막아요
create or replace function public.club_dues_sync(admin text, rows jsonb, ledger timestamptz) returns boolean language plpgsql security definer set search_path='' as $$ begin perform club.need_key(admin);
  if ledger<(select ledger_at from club.settings where id=1) then return false; end if;
  if jsonb_typeof(rows)<>'array' or jsonb_array_length(rows)>3000 then raise exception 'BAD'; end if;
  update club.settings set ledger_at=least(ledger,now()) where id=1 and ledger is not null;
  insert into club.dues as d(member,month,amount,late,due,paid) select x->>'member',x->>'month',(x->>'amount')::int,coalesce((x->>'late')::int,0),(x->>'due')::date,(x->>'paid')::boolean from jsonb_array_elements(rows) x join club.members m on m.name=x->>'member'
    on conflict(member,month) do update set amount=excluded.amount,late=excluded.late,due=excluded.due,paid=excluded.paid or d.approved_at is not null,claimed_at=case when excluded.paid then null else d.claimed_at end;
  delete from club.dues d where not exists(select 1 from jsonb_array_elements(rows) x where x->>'member'=d.member and x->>'month'=d.month); return true; end $$;
create or replace function public.club_dues_claim(token text, ms text[], is_on boolean) returns int language plpgsql security definer set search_path='' as $$ declare me text:=club.need_member(token); n int; a int; begin
  with u as (update club.dues set claimed_at=case when is_on then now() end where member=me and month=any(ms) and not paid and (claimed_at is null)=is_on returning amount) select count(*),coalesce(sum(amount),0) into n,a from u;
  if n>0 and is_on then perform club.tell_keys('claim','회비 납부를 확인해 주세요',me||' · '||n||'개월 '||to_char(a,'FM999,999,999')||'원','#dues'); perform club.kick(); end if; return n; end $$;
-- st: paid 승인, due 돌려보내기(승인 취소 포함). tell=false면 본인에게 알리지 않아요
create or replace function public.club_dues_set(admin text, who text, ms text[], st text, n text default '', tell boolean default true) returns void language plpgsql security definer set search_path='' as $$ declare a int; w text; begin perform club.need_key(admin);
  if st not in('paid','due') then raise exception 'BAD'; end if;
  with u as (update club.dues set paid=st='paid',approved_at=case when st='paid' then now() end,claimed_at=null,note=left(coalesce(n,''),80),reminded_at=now() where member=who and month=any(ms) returning month,amount) select sum(amount),string_agg(substr(month,6)::int||'월',', ' order by month) into a,w from u;
  if a is null then raise exception 'NONE'; end if;
  if tell then if st='paid' then perform club.tell(who,'duespaid','회비 납부를 확인했어요',w||' '||to_char(a,'FM999,999,999')||'원','#dues'); else perform club.tell(who,'dues','회비 입금이 확인되지 않아요',w||' · '||coalesce(nullif(n,''),'보낸 날짜와 이름을 임원에게 알려주세요.'),'#dues'); end if; perform club.kick(); end if; end $$;
create or replace function public.club_check(admin text, token text) returns void language plpgsql security definer set search_path='' as $$ begin perform club.need_admin(admin); update club.settings set checked_at=now(),checked_by=club.who(token) where id=1; end $$;
-- ───────── 푸시 발송 함수(Edge Function)만 부르는 것 ─────────
-- 전술 글 이해(AI) 하루 횟수. 무료 한도를 다른 사람이 써버리지 못하게 서버만 불러요
alter table club.settings add column if not exists ai_day date, add column if not exists ai_n int not null default 0;
create or replace function public.club_ai_take(k text) returns int language plpgsql security definer set search_path='' as $$ declare td date:=(now() at time zone 'Asia/Seoul')::date; n int; begin perform club.need_admin(k);
  update club.settings set ai_n=case when ai_day=td then ai_n+1 else 1 end,ai_day=td where id=1 returning ai_n into n; if n>60 then raise exception 'MANYAI'; end if; return 60-n; end $$;

create or replace function public.club_push_take(k text) returns jsonb language plpgsql security definer set search_path='' as $$
declare out jsonb; begin
  if k is null or k<>(select push_key from club.settings where id=1) then raise exception 'KEY'; end if;
  update club.notifs n set push='nosub',push_at=now() where push='queued' and not exists(select 1 from club.subs s where s.member=n.member);
  with q as (select id from club.notifs where push='queued' order by id limit 100 for update skip locked), t as (update club.notifs n set push='taken',push_at=now() from q where n.id=q.id returning n.*)
  select jsonb_agg(jsonb_build_object('id',t.id,'title',t.title,'body',t.body,'url',t.url,'kind',t.kind,'subs',(select jsonb_agg(jsonb_build_object('endpoint',s.endpoint,'p256dh',s.p256dh,'auth',s.auth)) from club.subs s where s.member=t.member))) into out from t;
  return jsonb_build_object('vapid',(select vapid from club.settings where id=1),'jobs',coalesce(out,'[]')); end $$;
create or replace function public.club_push_done(k text, sent bigint[], failed bigint[], gone text[], vapid jsonb default null) returns void language plpgsql security definer set search_path='' as $$ begin
  if k is null or k<>(select push_key from club.settings where id=1) then raise exception 'KEY'; end if;
  update club.notifs set push='sent',push_at=now() where id=any(sent); update club.notifs set push='failed',push_at=now() where id=any(failed);
  delete from club.subs where endpoint=any(gone); if club_push_done.vapid is not null then update club.settings s set vapid=club_push_done.vapid where s.id=1 and s.vapid is null; end if; end $$;

do $$ declare f record; r text; begin
  for f in select p.oid::regprocedure as sig, p.proname, n.nspname from pg_proc p join pg_namespace n on n.oid=p.pronamespace where (n.nspname='public' and p.proname like 'club\_%') or n.nspname='club' loop
    execute format('revoke all on function %s from public',f.sig);
    foreach r in array array['anon','authenticated'] loop execute format('revoke all on function %s from %I',f.sig,r); end loop;
    if f.nspname='public' then
      if f.proname in('club_push_take','club_push_done','club_ai_take') then execute format('grant execute on function %s to service_role',f.sig);
      else execute format('grant execute on function %s to anon',f.sig); end if; end if;
  end loop; end $$;

-- 회칙 첫 내용. 장부 화면에 이미 적혀 있던 조항만 옮겼어요. 나머지 조항은 앱의 회칙 화면에서 추가해 주세요.
insert into club.rules(ord,title,body) select * from (values
  (3,'제3조 (가입)','가입 월은 첫 회비를 낸 달로 한다.'),
  (4,'제4조 (회비)','회비는 매월 10일까지 20,000원을 낸다. 마감이 지나면 1주마다 연체료 5,000원이 붙는다.'),
  (5,'제5조 (결장)','한 달을 빠지는 회원은 그달 회비를 5,000원으로 한다.'),
  (9,'제9조 (징계)','회비를 3개월 넘게 내지 않으면 징계를 검토한다.'),
  (11,'제11조 (회계 공개)','총무는 매월 마지막 주에 수입과 지출을 단체 채팅방에 공개한다.')) v(a,b,c)
where not exists(select 1 from club.rules);

-- Supabase에서 한 번만 실행. 5분마다 독려·벌금·시청 마감을 확인해요.
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.schedule('club-tick','*/5 * * * *','select club.tick()');

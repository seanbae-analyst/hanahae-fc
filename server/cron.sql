-- Supabase에서 한 번만 실행. 5분마다 독려·벌금·시청 마감을 확인해요.
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.schedule('club-tick','*/5 * * * *','select club.tick()');
-- 실행 기록은 일주일치만 남겨요
select cron.schedule('club-clean','10 19 * * *',$$delete from cron.job_run_details where jobid in (select jobid from cron.job where jobname like 'club-%') and end_time < now() - interval '7 days'$$);

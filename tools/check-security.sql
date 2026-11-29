-- 牛室 ERP · 安全检查（只读，不会改任何东西；可以随时跑）
-- 用法：Supabase（牛室项目 cogxtzduusuzjumsdkxy）→ SQL Editor → 新开一个 query → 贴上 → Run。
-- 结果只有一张表，每一行一项检查：最右边「通过」全部是 ✅ 才是安全的；有 ❌ 就截图给 Claude。
-- （Supabase 一次只显示最后一个结果，所以这份把所有检查合成了一张表。2026-11-29 改成照明记 mk179 的规则：erp_store 拆成四条。）
with c as (
  select 1 as n, '四张表都开了行级安全（erp_store / erp_users / erp_push_subs / erp_invite_codes）' as 检查项,
         (select count(*) from pg_class c join pg_namespace s on s.oid=c.relnamespace
           where s.nspname='public' and c.relname in ('erp_store','erp_users','erp_push_subs','erp_invite_codes') and c.relrowsecurity)::text as 实际,
         '4' as 应该是
  union all select 2, 'erp_store 有 4 条「key-locked」规则（读/增/改/删各一条）',
         (select count(*) from pg_policies where schemaname='public' and tablename='erp_store' and policyname like 'erp\_store key-locked %')::text, '4'
  union all select 3, 'erp_store 一共只有这 4 条规则（不能有漏网的旧规则）',
         (select count(*) from pg_policies where schemaname='public' and tablename='erp_store')::text, '4'
  union all select 4, 'erp_users 是新版的 4 条规则（读/增/改/删），没有多余的',
         (select count(*) from pg_policies where schemaname='public' and tablename='erp_users'
           and policyname in ('erp_users select self or admin','erp_users insert self via invite or admin','erp_users update admin only','erp_users delete admin only'))::text
         || ' / 共 ' || (select count(*) from pg_policies where schemaname='public' and tablename='erp_users')::text,
         '4 / 共 4'
  union all select 5, '推送订阅 erp_push_subs：4 条「own」规则（只能动自己邮箱的订阅），一共只有这 4 条',
         (select count(*) from pg_policies where schemaname='public' and tablename='erp_push_subs' and policyname like 'erp\_push\_subs own %')::text
         || ' / 共 ' || (select count(*) from pg_policies where schemaname='public' and tablename='erp_push_subs')::text,
         '4 / 共 4'
  union all select 6, '付款收据桶 receipts 的规则条数（没建桶＝0 条，算正常）',
         (select count(*) from pg_policies where schemaname='storage' and tablename='objects' and policyname ilike '%receipt%')::text,
         case when exists(select 1 from storage.buckets where id='receipts') then '4' else '0' end
  union all select 7, '漏网的「全部动作(ALL)」宽松规则条数',
         (select count(*) from pg_policies where cmd='ALL' and ((schemaname='public' and tablename like 'erp\_%') or (schemaname='storage' and tablename='objects' and policyname ilike '%receipt%')))::text, '0'
  union all select 8, '邀请码表网页读不到（anon / authenticated 都没有读取权）',
         (has_table_privilege('anon','public.erp_invite_codes','select') or has_table_privilege('authenticated','public.erp_invite_codes','select'))::text, 'false'
  union all select 9, '旧的注册触发器已拿掉（auth.users 上不该有触发器）',
         coalesce((select string_agg(tgname, ' / ') from pg_trigger where tgrelid='auth.users'::regclass and not tgisinternal),'（没有）'), '（没有）'
  union all select 10, '上锁/把关/推送登记用的函数都在',
         (select count(distinct proname) from pg_proc p join pg_namespace n on n.oid=p.pronamespace
           where n.nspname='public' and proname in ('erp_key_ok','erp_del_ok','is_whitelisted','is_admin','erp_is_owner','erp_req_guard','erp_orders_guard','erp_strip_rcv','erp_users_guard','erp_receipt_ok','erp_push_register','erp_push_unregister','invite_info'))::text, '13'
  union all select 11, '三个把关触发器都在（调拨申请 / 订货单 / 账号表）',
         (select count(distinct tgname) from pg_trigger where not tgisinternal and tgname in ('erp_req_guard','erp_orders_guard','erp_users_guard'))::text, '3'
  union all select 12, '上锁函数都是 plpgsql（牛室踩过的无限递归坑）',
         (select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace join pg_language l on l.oid=p.prolang
           where n.nspname='public' and p.proname in ('erp_key_ok','erp_del_ok','is_whitelisted','is_admin','erp_is_owner','erp_users_is_empty','erp_req_guard','erp_orders_guard','erp_users_guard') and l.lanname<>'plpgsql')::text || ' 个不是', '0 个不是'
  union all select 13, '白名单岗位代号都是牛室的（没有明记的 hrmgr / outletmgr / ckmgr）',
         coalesce((select string_agg(distinct role, ' / ') from public.erp_users
           where role not in ('owner','hrmanager','area','manager','storemgr','headchef','staff','ckmanager','ckstaff')),'（没有不认识的）'), '（没有不认识的）'
  union all select 14, '每个账号都填了分店（空的会读不到数据）',
         (select count(*) from public.erp_users where outlet is null or outlet='')::text || ' 个没填', '0 个没填'
  union all select 15, '创办人账号是启用中的执行董事',
         coalesce((select role || ' / ' || case when active then '启用' else '停用' end from public.erp_users where lower(email)='yxchong3@gmail.com'),'（找不到）'), 'owner / 启用'
  union all select 16, '在用的执行董事账号至少 1 个',
         (select count(*) from public.erp_users where role='owner' and active=true)::text, '>=1'
)
select n as 序号, 检查项, 实际, 应该是,
       case when (应该是 = '>=1' and 实际::int >= 1) or 实际 = 应该是 then '✅' else '❌' end as 通过
from c order by n;

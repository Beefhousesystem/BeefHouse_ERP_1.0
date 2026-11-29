-- ============================================================
-- 牛室 ERP · 换成明记版之后的数据库规则（2026-11-27，BUILD 1127a 起）
-- 用法：Supabase（牛室项目 cogxtzduusuzjumsdkxy）→ SQL Editor → New query → 粘贴全部 → Run。
-- 可重复运行。只动权限规则、注册方式和邀请码表；**不改、不删任何业务数据**（erp_store 里的内容一行都不碰）。
-- ⚠️ 只能在牛室的项目跑，绝不能在明记的项目（kmcdokwiyetlmsrdlgqw）跑。
--
-- 做了什么：
--  1. 拿掉旧的注册触发器 on_auth_user_created / handle_new_user（旧邀请码写在里面）。
--     改成明记的方式：管理员先在「设置 → 白名单」加邮箱，对方注册就能进；也可以用邀请码自己注册。
--  2. 新建邀请码私有表 erp_invite_codes（网页读不到整张表），第一次跑会自动生成一组新码，
--     结果在最下面那个查询里显示。码不要存回 GitHub（仓库是公开的）。
--  3. 白名单 erp_users：自己能读自己；执行董事/人事经理/运营经理能管理。
--     系统最高权限账号（yxchong3@gmail.com）只有本人能改；执行董事账号只有执行董事能动。
--  4.（已搬到 bh-store-lock.sql）erp_store 每个 key 按岗位/分店上锁（照明记的规则，岗位代号用牛室的）：
--       erpv2:b1、erpv2:ck …（分店整包）    执行董事 owner / 人事经理 hrmanager：全部
--                                           运营经理 area：所有分店，不含中央厨房 ck
--                                           店面经理 manager / 店长 storemgr / 厨师长 headchef / 员工 staff：只有自己那间
--                                           中央经理 ckmanager / 中央员工 ckstaff：只有 ck
--       erpv2:payroll:*（薪资记录）         owner/hrmanager 读写；店面经理只读本店；其他人读不到
--       erpv2:orders、erpv2:ckorder         所有白名单账号可读写
--       erpv2:roleperms                     所有人可读；owner/hrmanager/area 能写
--       erpv2:req:<发起店>:<被申请店>:<编号>  跨店调拨申请：双方店能读写；谁能批准由触发器 erp_req_guard 把关
--       其他 key（例如 erpv2:payroll:bak:*）只有 owner/hrmanager
--  5.（已搬到 bh-store-lock.sql）推送订阅表、收据储存桶的规则。
-- 所有函数都用 language plpgsql（牛室踩过的坑：language sql 会在规则里无限递归，报 42P17）。
-- ============================================================

-- ========== 0. 跑之前先看一眼（不改东西）：岗位/分店空白的账号会读不到数据，先在白名单补好 ==========
-- select email, role, outlet, active from public.erp_users order by role, email;

-- ========== 1. 拿掉旧的注册触发器（旧邀请码在里面） ==========
drop trigger if exists on_auth_user_created on auth.users;
drop trigger if exists on_auth_user_created_invite on auth.users;
drop function if exists public.handle_new_user() cascade;

-- ========== 2. 邀请码私有表 + 查询函数 ==========
create table if not exists public.erp_invite_codes (
  code   text primary key,          -- 一律小写
  role   text not null,
  outlet text not null
);
alter table public.erp_invite_codes enable row level security;
revoke all on public.erp_invite_codes from anon, authenticated;

create or replace function public.invite_role(code text)
returns text language plpgsql stable security definer set search_path = public as $$
declare r text;
begin
  select c.role into r from public.erp_invite_codes c where c.code = lower(coalesce(invite_role.code,''));
  return r;
end; $$;

create or replace function public.invite_outlet(code text)
returns text language plpgsql stable security definer set search_path = public as $$
declare o text;
begin
  select c.outlet into o from public.erp_invite_codes c where c.code = lower(coalesce(invite_outlet.code,''));
  return o;
end; $$;

create or replace function public.invite_info(code text)
returns json language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  select json_build_object('role', c.role, 'outlet', c.outlet) into r
    from public.erp_invite_codes c where c.code = lower(coalesce(invite_info.code,''));
  return r;
end; $$;
grant execute on function public.invite_info(text) to anon, authenticated;

-- 第一次跑（表是空的）才生成：每个岗位一个 10 位随机码。以后要换码：delete from public.erp_invite_codes; 再跑一次这份。
-- 人事经理、执行董事不发邀请码：由执行董事在「设置 → 白名单」直接加。
insert into public.erp_invite_codes(code, role, outlet)
select substr(md5(random()::text || clock_timestamp()::text || x.role), 1, 10), x.role, x.outlet
  from (values ('area','all'), ('manager','b1'), ('storemgr','b1'), ('headchef','b1'), ('staff','b1'),
               ('ckmanager','ck'), ('ckstaff','ck')) as x(role, outlet)
 where not exists (select 1 from public.erp_invite_codes);

-- ========== 3. 「现在登录的是谁」 ==========
create or replace function public.my_email()
returns text language plpgsql stable as $$
begin
  return lower(coalesce(auth.jwt()->>'email',''));
end; $$;

create or replace function public.is_whitelisted()
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return exists(select 1 from public.erp_users where lower(email) = public.my_email() and active = true);
end; $$;

create or replace function public.is_admin()
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return exists(select 1 from public.erp_users
                 where lower(email) = public.my_email() and active = true and role in ('owner','hrmanager','area'));
end; $$;

create or replace function public.erp_is_owner()
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return exists(select 1 from public.erp_users where lower(email) = public.my_email() and active = true and role = 'owner');
end; $$;

create or replace function public.erp_users_is_empty()
returns boolean language plpgsql stable security definer set search_path = public as $$
begin
  return not exists(select 1 from public.erp_users);
end; $$;

-- ========== 4. 白名单 erp_users 的规则（先清掉表上所有旧规则，避免旧的宽松规则还留着） ==========
alter table public.erp_users enable row level security;
do $$
declare p record;
begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'erp_users' loop
    execute format('drop policy if exists %I on public.erp_users', p.policyname);
  end loop;
end $$;

create policy "erp_users select self or admin"
  on public.erp_users for select to authenticated
  using (public.is_admin() or lower(email) = public.my_email());

-- 新增：管理员加人 / 第一位注册者变执行董事 / 创办人邮箱 / 凭邀请码自己加
create policy "erp_users insert self via invite or admin"
  on public.erp_users for insert to authenticated
  with check (
    (public.is_admin()
      and (role <> 'owner' or public.erp_is_owner())
      and (lower(email) <> 'yxchong3@gmail.com' or public.my_email() = 'yxchong3@gmail.com'))
    or (
      lower(email) = public.my_email()
      and (
        (role = 'owner' and public.erp_users_is_empty())
        or (role = 'owner' and lower(email) = 'yxchong3@gmail.com')
        or (role = public.invite_role(auth.jwt()->'user_metadata'->>'invite_code')
            and outlet = public.invite_outlet(auth.jwt()->'user_metadata'->>'invite_code'))
      )
    )
  );

-- 改 / 删：管理员才能；执行董事账号只有执行董事能动；创办人账号只有本人能动
create policy "erp_users update admin only"
  on public.erp_users for update to authenticated
  using (public.is_admin()
         and (role <> 'owner' or public.erp_is_owner())
         and (lower(email) <> 'yxchong3@gmail.com' or public.my_email() = 'yxchong3@gmail.com'))
  with check (public.is_admin()
         and (role <> 'owner' or public.erp_is_owner())
         and (lower(email) <> 'yxchong3@gmail.com' or public.my_email() = 'yxchong3@gmail.com'));

create policy "erp_users delete admin only"
  on public.erp_users for delete to authenticated
  using (public.is_admin()
         and (role <> 'owner' or public.erp_is_owner())
         and lower(email) <> 'yxchong3@gmail.com');

-- ========== 5/6. erp_store 上锁、调拨/订货单/账号把关、推送订阅、收据桶 ==========
-- 这些已经搬到 bh-store-lock.sql（2026-11-29 起，照明记 mk179 的做法，改成 select/insert/update/delete 四条规则）。
-- ⚠️ 全新安装时：这份跑完之后要再跑 bh-store-lock.sql。以后只是换邀请码而重跑这份，不会动 erp_store 的规则，不用再跑那份。
-- （旧版这里有一条 for all 的 erp_store 规则，「能读就能删」，已拿掉，不要再装回去。）

-- ========== 7. 结果：新的邀请码（只在这里看，不要存进 GitHub） ==========
select role as "岗位", outlet as "分店", code as "邀请码" from public.erp_invite_codes order by role;

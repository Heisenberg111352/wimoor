-- ============================================================
-- 创建全权限账号 superadmin / admin123
--   mysql -h127.0.0.1 -uroot -proot --default-character-set=utf8mb4 < run/create_superadmin.sql
--
-- 幂等：可重复执行，已存在的 superadmin 及其公司/角色会先被清理再重建。
--
-- 为什么要用 type='manager' 的角色：
--   SysMenuServiceImpl.listRoute() 对 usertype=admin 会调用
--   filterMenuBySystemId(menuList, "1010")，把菜单硬裁剪成只剩「系统」分组。
--   usertype 由 t_role.type + issystem 推导，全权限账号必须走 manager。
--
-- 密码算法（PasswordHelper）：
--   SimpleHash("md5", password, bytes(account + salt), 2)
--   注意：哈希依赖 account 字符串本身，改账号名必须同步重算密码。
-- ============================================================

SET @account = 'superadmin';
SET @salt    = 'f633f1f3-1980-456c-8e49-152e57548d05';
SET @pwd     = 'e4caafa3974fd0524c922f3b97b4619d';   -- 明文 admin123

-- ---------- 0. 清理旧数据（保证幂等） ----------
SET @old_uid = (SELECT id FROM db_admin.t_user WHERE account = @account LIMIT 1);
SET @old_shopid = (SELECT shop_id FROM db_admin.t_user_shop WHERE user_id = @old_uid LIMIT 1);

DELETE FROM db_admin.t_sys_role_permission
 WHERE role_id IN (SELECT id FROM db_admin.t_role WHERE shopid = @old_shopid);
DELETE FROM db_admin.t_sys_role_menu
 WHERE role_id IN (SELECT id FROM db_admin.t_role WHERE shopid = @old_shopid);
DELETE FROM db_admin.t_user_role WHERE user_id = @old_uid;
DELETE FROM db_admin.t_user_shop WHERE user_id = @old_uid;
DELETE FROM db_admin.t_role      WHERE shopid = @old_shopid;
DELETE FROM db_admin.t_manager_limit WHERE shopId = @old_shopid;
DELETE FROM db_admin.t_userinfo  WHERE id = @old_uid;
DELETE FROM db_admin.t_user      WHERE id = @old_uid;
DELETE FROM db_admin.t_shop      WHERE id = @old_shopid;

-- ---------- 1. 生成新 ID ----------
SET @uid    = uuid_short();
SET @shopid = uuid_short();
SET @roleid = uuid_short();

-- ---------- 2. 公司(店铺) ----------
INSERT INTO db_admin.t_shop (id, name, remark, invitecode)
VALUES (@shopid, '超级管理员公司', '全权限账号所属公司', 'SADM001');

-- ---------- 3. 角色：manager + issystem=1 => usertype=manager ----------
INSERT INTO db_admin.t_role (id, name, type, issystem, shopid)
VALUES (@roleid, '超级管理员', 'manager', 1, @shopid);

-- ---------- 4. 用户 ----------
-- leader_id 指向自身：findShopIdByUserId 靠 leader_id 找公司，指向别人会取不到店铺
INSERT INTO db_admin.t_user
 (id, account, password, salt, leader_id, createDate, losingEffect,
  logicDelete, disable, isActive, hasEmail, member, ftype)
VALUES
 (@uid, @account, @pwd, @salt, @uid, NOW(), '2099-12-31',
  0, 0, 1, 0, 0, 'email');

INSERT INTO db_admin.t_userinfo (id, name, company, remark)
VALUES (@uid, '超级管理员', '超级管理员公司', '拥有全部菜单与功能权限');

-- ---------- 5. 用户-角色 / 用户-公司 ----------
INSERT INTO db_admin.t_user_role (id, user_id, role_id) VALUES (uuid_short(), @uid, @roleid);
INSERT INTO db_admin.t_user_shop (id, user_id, shop_id) VALUES (uuid_short(), @uid, @shopid);

-- ---------- 6. 角色绑定全部菜单 ----------
INSERT INTO db_admin.t_sys_role_menu (role_id, menu_id)
SELECT @roleid, id FROM db_admin.t_sys_menu;

-- ---------- 7. 角色绑定全部按钮/URL 权限 ----------
INSERT INTO db_admin.t_sys_role_permission (role_id, permission_id)
SELECT @roleid, id FROM db_admin.t_sys_permission;

-- ---------- 8. 套餐限制 ----------
-- 缺失会导致非 admin 账号调用 /menus/companytree 时空指针
INSERT INTO db_admin.t_manager_limit
 (id, shopId, tariffpackage, maxShopCount, maxMarketCount, maxProductCount,
  maxOrderCount, maxMember, maxProfitPlanCount, maxdayOpenAdvCount,
  existShopCount, existMarketCount, existProductCount, existOrderCount,
  existMember, existProfitPlanCount, existdayOpenAdvCount,
  expirationTime, effectiveTime, createtime, opratetime)
VALUES
 (uuid_short(), @shopid, 4, 100000000, 100000000, 100000000,
  100000000, 100000000, 100000000, 100000000,
  0, 0, 0, 0, 0, 0, 0,
  '2099-12-31', CURDATE(), NOW(), NOW());

-- ---------- 9. 结果 ----------
SELECT @uid AS user_id, @shopid AS shop_id, @roleid AS role_id,
       (SELECT COUNT(*) FROM db_admin.t_sys_role_menu WHERE role_id = @roleid) AS menus,
       (SELECT COUNT(*) FROM db_admin.t_sys_role_permission WHERE role_id = @roleid) AS perms;

<script setup>
/**
 * 管理员「账号管理」面板。
 *
 * 权限说明：这里只是把管理接口包成界面，真正的拦截在后端——
 * 普通用户即使把按钮改成可见，所有请求也会 403，界面只负责把 403 文案如实显示出来。
 *
 * 自我保护与后端保持一致：不能改自己的角色、不能禁用自己、不能删自己。
 * 后端在这些情况下返回 409，本组件直接展示 detail。
 */
import { computed, ref, watch } from 'vue'
import { api } from '../api/client'

const props = defineProps({
  open: { type: Boolean, default: false },
  /** 当前登录账号，用于标记「我」这一行并禁用自伤操作 */
  me: { type: Object, default: null },
})

const emit = defineEmits(['close', 'notify'])

const users = ref([])
const stats = ref(null)
const loading = ref(false)
const error = ref('')
const busyId = ref(0)

/* 新建账号表单 */
const draft = ref({ username: '', password: '', role: 'user' })
const creating = ref(false)

/* 重置密码：正在给哪个账号改 */
const resetTarget = ref(null)
const resetPassword = ref('')
const resetting = ref(false)

const adminCount = computed(() => users.value.filter((u) => u.role === 'admin' && !u.disabled).length)

function notify(message, type = 'info') {
  emit('notify', { message, type })
}

async function load() {
  loading.value = true
  error.value = ''
  try {
    const [page, overview] = await Promise.all([api.adminListUsers({ limit: 200 }), api.adminStats()])
    users.value = page.items
    stats.value = overview
  } catch (err) {
    // 403 就显示「权限不足」，不做任何猜测或降级
    error.value = err.message
  } finally {
    loading.value = false
  }
}

watch(
  () => props.open,
  (open) => {
    if (open) {
      draft.value = { username: '', password: '', role: 'user' }
      resetTarget.value = null
      resetPassword.value = ''
      load()
    }
  },
)

async function createUser() {
  error.value = ''
  if (!draft.value.username.trim() || !draft.value.password) {
    error.value = '请填写用户名和密码'
    return
  }
  creating.value = true
  try {
    await api.adminCreateUser({
      username: draft.value.username.trim(),
      password: draft.value.password,
      role: draft.value.role,
    })
    draft.value = { username: '', password: '', role: 'user' }
    notify('账号已创建', 'success')
    await load()
  } catch (err) {
    error.value = err.message
  } finally {
    creating.value = false
  }
}

async function run(id, fn, successMessage) {
  error.value = ''
  busyId.value = id
  try {
    await fn()
    if (successMessage) notify(successMessage, 'success')
    await load()
  } catch (err) {
    error.value = err.message
  } finally {
    busyId.value = 0
  }
}

function toggleRole(user) {
  const next = user.role === 'admin' ? 'user' : 'admin'
  const tip = next === 'admin' ? `把 ${user.username} 提升为管理员？` : `取消 ${user.username} 的管理员权限？`
  if (!window.confirm(tip)) return
  run(user.id, () => api.adminUpdateUser(user.id, { role: next }), '角色已更新')
}

function toggleDisabled(user) {
  const tip = user.disabled ? `恢复 ${user.username} 的登录？` : `禁用 ${user.username}？其登录状态会立即失效。`
  if (!window.confirm(tip)) return
  run(user.id, () => api.adminUpdateUser(user.id, { disabled: !user.disabled }), user.disabled ? '已恢复' : '已禁用')
}

function openReset(user) {
  resetTarget.value = user
  resetPassword.value = ''
  error.value = ''
}

async function submitReset() {
  if (!resetTarget.value) return
  resetting.value = true
  error.value = ''
  try {
    await api.adminUpdateUser(resetTarget.value.id, { password: resetPassword.value })
    const wasSelf = props.me && resetTarget.value.id === props.me.id
    resetTarget.value = null
    resetPassword.value = ''
    notify(wasSelf ? '密码已修改，请重新登录' : '密码已重置，旧登录状态已失效', 'success')
    await load()
    if (wasSelf) emit('close')
  } catch (err) {
    error.value = err.message
  } finally {
    resetting.value = false
  }
}

function removeUser(user) {
  const purge = window.confirm(
    `删除账号 ${user.username}？\n\n点「确定」= 只删账号，保留其日程数据\n点「取消」= 什么都不做`,
  )
  if (!purge) return
  run(user.id, () => api.adminDeleteUser(user.id, false), '账号已删除（数据保留）')
}

function shortTime(value) {
  if (!value) return '—'
  return String(value).replace('T', ' ').slice(0, 16)
}

function isMe(user) {
  return props.me != null && user.id === props.me.id
}
</script>

<template>
  <div v-if="open" class="modal-mask" @click.self="emit('close')">
    <div class="modal-card admin-card">
      <h3>账号管理</h3>
      <p class="modal-hint">
        这里管理的是<strong>登录账号</strong>；普通用户即使登录成功，调用这些接口也会被后端拒绝（403）。
      </p>

      <div v-if="stats" class="stat-row">
        <span>账号 {{ stats.users_total }}</span>
        <span>可用管理员 {{ stats.admins_total }}</span>
        <span>已禁用 {{ stats.disabled_total }}</span>
        <span>日程总数 {{ stats.schedules_total }}</span>
        <span>活跃会话 {{ stats.active_sessions }}</span>
      </div>

      <p v-if="error" class="field-error">{{ error }}</p>

      <div class="table-wrap">
        <p v-if="loading" class="modal-hint">加载中…</p>
        <table v-else class="admin-table">
          <thead>
            <tr>
              <th>ID</th>
              <th>用户名</th>
              <th>角色</th>
              <th>状态</th>
              <th>最近登录</th>
              <th>操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="user in users" :key="user.id" :class="{ 'row-me': isMe(user) }">
              <td>{{ user.id }}</td>
              <td>
                {{ user.username }}
                <span v-if="isMe(user)" class="tag-me">我</span>
              </td>
              <td>
                <span class="role-tag" :class="user.role === 'admin' ? 'role-admin' : 'role-user'">
                  {{ user.role === 'admin' ? '管理员' : '普通用户' }}
                </span>
              </td>
              <td>
                <span v-if="user.disabled" class="state-off">已禁用</span>
                <span v-else class="state-on">正常</span>
              </td>
              <td class="muted">{{ shortTime(user.last_login_at) }}</td>
              <td class="ops">
                <button
                  class="btn btn-xs"
                  type="button"
                  :disabled="busyId === user.id || isMe(user)"
                  :title="isMe(user) ? '不能修改自己的角色' : ''"
                  @click="toggleRole(user)"
                >
                  {{ user.role === 'admin' ? '降为普通' : '设为管理员' }}
                </button>
                <button
                  class="btn btn-xs"
                  type="button"
                  :disabled="busyId === user.id || isMe(user)"
                  :title="isMe(user) ? '不能禁用自己' : ''"
                  @click="toggleDisabled(user)"
                >
                  {{ user.disabled ? '恢复' : '禁用' }}
                </button>
                <button class="btn btn-xs" type="button" :disabled="busyId === user.id" @click="openReset(user)">
                  改密码
                </button>
                <button
                  class="btn btn-xs btn-danger"
                  type="button"
                  :disabled="busyId === user.id || isMe(user)"
                  :title="isMe(user) ? '不能删除自己' : ''"
                  @click="removeUser(user)"
                >
                  删除
                </button>
              </td>
            </tr>
            <tr v-if="!users.length">
              <td colspan="6" class="muted">还没有账号</td>
            </tr>
          </tbody>
        </table>
      </div>

      <div class="create-box">
        <strong>新建账号</strong>
        <div class="create-row">
          <input v-model="draft.username" placeholder="用户名（3-32 位）" spellcheck="false" />
          <input v-model="draft.password" type="password" placeholder="密码（≥8 位，不能纯数字/字母）" />
          <select v-model="draft.role">
            <option value="user">普通用户</option>
            <option value="admin">管理员</option>
          </select>
          <button class="btn btn-primary btn-sm" type="button" :disabled="creating" @click="createUser">
            {{ creating ? '创建中…' : '创建' }}
          </button>
        </div>
        <p v-if="adminCount === 0" class="field-error">系统里没有可用管理员了，请尽快恢复一个。</p>
      </div>

      <div v-if="resetTarget" class="reset-box">
        <strong>重置 {{ resetTarget.username }} 的密码</strong>
        <div class="create-row">
          <input
            v-model="resetPassword"
            type="password"
            placeholder="新密码（≥8 位）"
            @keyup.enter="submitReset"
          />
          <button class="btn btn-primary btn-sm" type="button" :disabled="resetting" @click="submitReset">
            {{ resetting ? '保存中…' : '保存' }}
          </button>
          <button class="btn btn-sm" type="button" @click="resetTarget = null">取消</button>
        </div>
        <p class="modal-hint">改完该账号的旧登录状态会立即失效。</p>
      </div>

      <div class="modal-actions">
        <button class="btn btn-sm" type="button" @click="load">刷新</button>
        <span class="modal-spacer"></span>
        <button class="btn btn-sm" type="button" @click="emit('close')">关闭</button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.admin-card {
  width: min(860px, 94vw);
}

.stat-row {
  display: flex;
  flex-wrap: wrap;
  gap: 6px 16px;
  margin: 0 0 12px;
  color: #475569;
  font-size: 12px;
}

.table-wrap {
  max-height: 46vh;
  overflow: auto;
  border: 1px solid #e6ebf5;
  border-radius: 10px;
}

.admin-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 12px;
}

.admin-table th,
.admin-table td {
  padding: 7px 9px;
  text-align: left;
  border-bottom: 1px solid #eef2f9;
  white-space: nowrap;
}

.admin-table th {
  position: sticky;
  top: 0;
  background: #f7f9fd;
  color: #64748b;
  font-weight: 600;
}

.row-me {
  background: #f5f8ff;
}

.muted {
  color: #94a3b8;
}

.ops {
  display: flex;
  gap: 4px;
}

.btn-xs {
  padding: 3px 8px;
  font-size: 12px;
  border-radius: 6px;
}

.tag-me {
  margin-left: 4px;
  padding: 0 5px;
  border-radius: 4px;
  background: #e0e9ff;
  color: #2a4fd0;
  font-size: 11px;
}

.role-tag {
  padding: 1px 6px;
  border-radius: 4px;
  font-size: 11px;
}

.role-admin {
  background: #eef3ff;
  color: #2a4fd0;
}

.role-user {
  background: #f1f5f9;
  color: #475569;
}

.state-on {
  color: #15803d;
}

.state-off {
  color: #b91c1c;
}

.create-box,
.reset-box {
  margin-top: 12px;
  padding: 10px 12px;
  border: 1px solid #e6ebf5;
  border-radius: 10px;
  background: #fbfcff;
  font-size: 12px;
}

.create-row {
  display: flex;
  flex-wrap: wrap;
  gap: 8px;
  margin-top: 8px;
}

.create-row input,
.create-row select {
  padding: 6px 9px;
  border: 1px solid #dbe2ef;
  border-radius: 8px;
  font-size: 12px;
  min-width: 140px;
}

.create-row input[type='password'] {
  min-width: 190px;
}
</style>
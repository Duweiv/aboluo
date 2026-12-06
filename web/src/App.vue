<script setup>
/**
 * 应用根组件：负责数据加载、日历与表单的联动、提醒通知、ICS 导出。
 *
 * 数据流：
 *   后端 /api/schedules  ←→ schedules（当前视野内的日程）
 *   日历拖拽/拉伸 → PATCH → 重新加载
 *   提取面板保存 → bulk 接口 → 触发 saved 事件 → 重新加载
 */
import { computed, onBeforeUnmount, onMounted, reactive, ref } from 'vue'
import CalendarView from './components/CalendarView.vue'
import ExtractPanel from './components/ExtractPanel.vue'
import ScheduleForm from './components/ScheduleForm.vue'
import TimetableBoard from './components/TimetableBoard.vue'
import AdminPanel from './components/AdminPanel.vue'
import LoginModal from './components/LoginModal.vue'
import { api, clearToken, downloadBlob, getOwnerKey, getToken, setOwnerKey, setToken } from './api/client'
import { toLocalInput } from './utils/schedule'

const calendar = ref(null)
const types = ref([])
const llmEnabled = ref(false)
const appName = ref('文本日程提取系统')
const version = ref('')

const schedules = ref([])
const loading = ref(false)
const saving = ref(false)
const range = reactive({ start: '', end: '' })

const formOpen = ref(false)
const editing = ref(null)
const defaultRange = reactive({ start: '', end: '' })

const toasts = ref([])
const notifyPermission = ref(
  typeof window !== 'undefined' && 'Notification' in window ? Notification.permission : 'unsupported'
)

/* --------------------------- 课表视图 / 多选 --------------------------- */
/** 'calendar' 月历（FullCalendar） | 'timetable' 课表周视图 */
const viewMode = ref('calendar')
const selectionMode = ref(false)
const selectedIds = ref([])

/* ------------------------------ 学期设置 ------------------------------ */
const settingsOpen = ref(false)
const termStart = ref('') // YYYY-MM-DD；空表示未配置
const termStartDraft = ref('')
const savingSettings = ref(false)
/** 节次时间对照的文本草稿：每行形如 "3-4 10:00-11:40" */
const periodDraft = ref('')
const periodError = ref('')
/** 后端已保存的节次对照表（解析课表时后端会自动用它补时间） */
const periodMap = ref({})

/* ------------------------------ 登录态 ------------------------------ */
/**
 * 两层身份：登录用户（有角色、数据归账号）与匿名空间码（点开即用）。
 * 登录后服务端以账号为准，X-Owner-Key 不再起作用，所以空间码入口保留但不影响数据。
 */
const authUser = ref(null)
const loginOpen = ref(false)
const adminOpen = ref(false)
const loginNotice = ref('')

const roleLabel = computed(() => (authUser.value?.role === 'admin' ? '管理员' : '普通用户'))

/** 用本地令牌恢复登录态；失效、或不是管理员，都静默回到普通用户界面 */
async function refreshAuth() {
  if (!getToken()) {
    authUser.value = null
    return
  }
  try {
    const me = await api.me()
    if (me.role !== 'admin') {
      // 普通账号不允许停留在"已登录"状态：界面就是普通用户的
      clearToken()
      authUser.value = null
      return
    }
    authUser.value = me
  } catch {
    clearToken()
    authUser.value = null
  }
}

/** 登录成功后必须重新拉数据：数据范围从"空间码"切到"账号"了 */
async function handleLogin({ username, password }) {
  const result = await api.login(username, password)

  if (result.user.role !== 'admin') {
    // 普通账号走错入口：立刻作废令牌，界面仍然是普通用户界面
    setToken(result.token)
    try {
      await api.logout()
    } catch {
      clearToken()
    }
    throw new Error('该账号不是管理员，无法进入管理界面')
  }

  setToken(result.token)
  authUser.value = result.user
  loginOpen.value = false
  selectedIds.value = []
  schedules.value = []
  await Promise.all([loadSchedules(), loadSettings()])
  // 登录成功直接进入管理界面
  adminOpen.value = true
  pushToast(`管理员 ${result.user.username} 已进入管理界面`, 'success')
}

async function handleLogout() {
  try {
    await api.logout()
  } catch {
    // 令牌可能已过期：无论成功与否都清本地凭证
  }
  clearToken()
  authUser.value = null
  adminOpen.value = false
  selectedIds.value = []
  schedules.value = []
  await Promise.all([loadSchedules(), loadSettings()])
  pushToast('已退出登录，回到匿名空间码模式', 'info')
}

function openLogin() {
  loginNotice.value = ''
  loginOpen.value = true
}

/* ------------------------------ 空间码 ------------------------------ */
/**
 * 多人共用一个后端时靠空间码区分"这是谁的日程"：
 * 本机第一次打开自动生成一串，之后每个请求都带在 X-Owner-Key 头里。
 * 换设备/换浏览器时把码填进去即可拿回自己的数据（所以它不是密码，是钥匙）。
 */
const ownerKey = ref(getOwnerKey())
const spaceOpen = ref(false)
const spaceDraft = ref('')
const spaceError = ref('')

function openSpace() {
  spaceDraft.value = ownerKey.value
  spaceError.value = ''
  spaceOpen.value = true
}

async function copySpaceCode() {
  try {
    await navigator.clipboard.writeText(ownerKey.value)
    pushToast('空间码已复制，换设备时粘贴即可', 'success')
  } catch {
    pushToast('浏览器拒绝了剪贴板访问，请手动选中复制', 'error')
  }
}

/** 切换空间码：切完立刻重新拉数据，避免看到上一个空间的日程 */
async function switchSpace() {
  const cleaned = spaceDraft.value.trim()
  if (!/^[A-Za-z0-9_-]{4,64}$/.test(cleaned)) {
    spaceError.value = '只允许 4-64 位字母、数字、下划线或连字符'
    return
  }
  try {
    setOwnerKey(cleaned)
  } catch (err) {
    spaceError.value = err.message
    return
  }
  ownerKey.value = cleaned
  spaceOpen.value = false
  selectedIds.value = []
  schedules.value = []
  await Promise.all([loadSchedules(), loadSettings()])
  pushToast('已切换到新空间', 'success')
}

let toastSeed = 0
let reminderTimer = null
const notified = new Set()

/* ------------------------------ 基础工具 ------------------------------ */
function pushToast(message, type = 'info') {
  const id = ++toastSeed
  toasts.value.push({ id, message, type })
  window.setTimeout(() => {
    toasts.value = toasts.value.filter((item) => item.id !== id)
  }, 3600)
}

/** 后端的朴素本地时间 → 用于比较的毫秒数 */
function parseLocal(value) {
  if (!value) return NaN
  return new Date(String(value).replace(' ', 'T')).getTime()
}

/* ------------------------------ 数据加载 ------------------------------ */
async function loadMeta() {
  try {
    const meta = await api.meta()
    types.value = meta.types
    llmEnabled.value = meta.llm_enabled
    appName.value = meta.app_name
    version.value = meta.version
  } catch (err) {
    pushToast(err.message, 'error')
  }
}

async function loadSchedules() {
  loading.value = true
  try {
    const params = {}
    if (range.start) params.start = range.start
    if (range.end) params.end = range.end
    const page = await api.listSchedules({ ...params, limit: 2000 })
    schedules.value = page.items
  } catch (err) {
    pushToast(err.message, 'error')
  } finally {
    loading.value = false
  }
}

/* ------------------------------ 日历交互 ------------------------------ */
function handleRangeChange(info) {
  range.start = info.start
  range.end = info.end
  loadSchedules()
}

function openCreate(start, end) {
  editing.value = null
  defaultRange.start = start
  defaultRange.end = end
  formOpen.value = true
}

function handleSelectRange({ start, end, allDay }) {
  if (allDay) {
    // 月视图里点某一天：给一个 09:00-10:00 的默认时段
    const day = String(start).slice(0, 10)
    openCreate(`${day}T09:00:00`, `${day}T10:00:00`)
  } else {
    openCreate(start, end)
  }
}

function handleEventClick(item) {
  editing.value = item
  formOpen.value = true
}

function closeForm() {
  formOpen.value = false
  editing.value = null
}

async function handleSubmit(payload, id) {
  saving.value = true
  try {
    if (id) {
      await api.updateSchedule(id, payload)
      pushToast('日程已更新', 'success')
    } else {
      await api.createSchedule(payload)
      pushToast('日程已创建', 'success')
    }
    closeForm()
    await loadSchedules()
  } catch (err) {
    pushToast(err.message, 'error')
  } finally {
    saving.value = false
  }
}

async function handleDelete(id) {
  saving.value = true
  try {
    await api.deleteSchedule(id)
    pushToast('日程已删除', 'success')
    closeForm()
    await loadSchedules()
  } catch (err) {
    pushToast(err.message, 'error')
  } finally {
    saving.value = false
  }
}

/** 拖拽 / 拉伸后同步到后端；失败则回滚视觉状态 */
async function handleEventChange({ event, revert }) {
  const payload = {
    start_time: event.start ? `${toLocalInput(event.start)}:00` : null,
    end_time: event.end ? `${toLocalInput(event.end)}:00` : null
  }
  try {
    await api.updateSchedule(Number(event.id), payload)
    pushToast('时间已调整', 'success')
    await loadSchedules()
  } catch (err) {
    revert()
    pushToast(err.message, 'error')
  }
}

/* --------------------------- 课表视图 / 多选 --------------------------- */
function switchView(mode) {
  viewMode.value = mode
  // 月历里没有勾选入口，切回月历时顺手退出多选，避免"选中了却看不见"
  if (mode !== 'timetable') exitSelection()
}

function enterSelection() {
  selectionMode.value = true
  selectedIds.value = []
}

function exitSelection() {
  selectionMode.value = false
  selectedIds.value = []
}

function toggleSelect(item) {
  const next = [...selectedIds.value]
  const index = next.indexOf(item.id)
  if (index >= 0) next.splice(index, 1)
  else next.push(item.id)
  selectedIds.value = next
}

const allSelected = computed(
  () => schedules.value.length > 0 && schedules.value.every((item) => selectedIds.value.includes(item.id))
)

function toggleSelectAll() {
  selectedIds.value = allSelected.value ? [] : schedules.value.map((item) => item.id)
}

async function deleteSelected() {
  const ids = [...selectedIds.value]
  if (!ids.length) return
  if (!window.confirm(`确定删除选中的 ${ids.length} 条日程？不可恢复`)) return
  try {
    const result = await api.bulkDelete(ids)
    exitSelection()
    await loadSchedules()
    pushToast(`已删除 ${result?.deleted ?? 0} 条`, 'success')
  } catch (err) {
    pushToast(err.message, 'error')
  }
}

/* ------------------------------ 学期设置 ------------------------------ */
async function loadSettings() {
  try {
    const settings = await api.getSettings()
    termStart.value = settings.term_start_date || ''
    periodMap.value = settings.period_map || {}
  } catch {
    // 后端离线时按"未配置"处理：周次一律显示待确认，不猜日期
    termStart.value = ''
    periodMap.value = {}
  }
}

function openSettings() {
  termStartDraft.value = termStart.value
  periodDraft.value = formatPeriodText(periodMap.value)
  periodError.value = ''
  settingsOpen.value = true
}

/** { "3-4": ["10:00","11:40"] } → 文本行，便于手工编辑 */
function formatPeriodText(map) {
  return Object.entries(map || {})
    .map(([key, value]) => `${key} ${value[0]}-${value[1]}`)
    .join('\n')
}

/**
 * 文本行 → { 节次: [开始, 结束] }。
 * 只做格式校验，**不提供任何默认值**：没填就是没有，解析时时间仍标待确认。
 */
function parsePeriodText(text) {
  const map = {}
  const errors = []
  text
    .split('\n')
    .map((line) => line.trim())
    .filter(Boolean)
    .forEach((line, index) => {
      const normalized = line.replace(/：/g, ':').replace(/[～~－—]/g, '-').replace(/\s+/g, ' ')
      const matched = normalized.match(/^(\d{1,2}(?:\s*-\s*\d{1,2})?)\s+(\d{1,2}:\d{2})\s*-\s*(\d{1,2}:\d{2})$/)
      if (!matched) {
        errors.push(`第 ${index + 1} 行格式不对：${line}（应为 "3-4 10:00-11:40"）`)
        return
      }
      const key = matched[1].replace(/\s/g, '')
      const start = matched[2].padStart(5, '0')
      const end = matched[3].padStart(5, '0')
      if (start >= end) {
        errors.push(`第 ${index + 1} 行结束时间必须晚于开始时间：${line}`)
        return
      }
      map[key] = [start, end]
    })
  return { map, errors }
}

async function saveTermStart() {
  const value = termStartDraft.value || null
  if (value) {
    const date = new Date(`${value}T00:00:00`)
    // 周次换算以周一为锚点，选错日期会整体错一周，直接拦下而不是自动修正
    if (date.getDay() !== 1) {
      pushToast('第 1 周必须从周一开始，请重新选择', 'error')
      return
    }
  }

  const { map, errors } = parsePeriodText(periodDraft.value)
  if (errors.length) {
    periodError.value = errors.join('；')
    pushToast(errors[0], 'error')
    return
  }

  savingSettings.value = true
  try {
    const updated = await api.updateSettings({ term_start_date: value, period_map: map })
    termStart.value = updated.term_start_date || ''
    periodMap.value = updated.period_map || {}
    periodDraft.value = formatPeriodText(periodMap.value)
    periodError.value = ''
    settingsOpen.value = false
    pushToast(
      Object.keys(map).length
        ? '已保存学期设置与节次时间对照，重新解析课表即可补齐时间'
        : '已保存学期设置',
      'success'
    )
  } catch (err) {
    pushToast(err.message, 'error')
  } finally {
    savingSettings.value = false
  }
}

/* ------------------------------ 提醒 ------------------------------ */
async function enableNotifications() {
  if (!('Notification' in window)) {
    pushToast('当前浏览器不支持系统通知', 'error')
    return
  }
  const permission = await Notification.requestPermission()
  notifyPermission.value = permission
  if (permission === 'granted') pushToast('已开启浏览器提醒', 'success')
  else pushToast('未获得通知权限，可在浏览器设置中开启', 'error')
}

/**
 * 每 30 秒检查一次：到点的提醒只触发一次。
 * 注：网页端提醒依赖页面保持打开；App 端使用系统本地通知，可离线触发。
 */
function checkReminders() {
  const now = Date.now()
  schedules.value.forEach((item) => {
    if (!item.remind_enabled) return
    const startAt = parseLocal(item.start_time)
    if (Number.isNaN(startAt)) return
    const remindAt = startAt - Number(item.remind_minutes) * 60000
    if (remindAt <= now && now - remindAt < 60000 && !notified.has(item.id)) {
      notified.add(item.id)
      pushToast(`提醒：${item.title} 即将开始`, 'info')
      if ('Notification' in window && Notification.permission === 'granted') {
        new Notification(`${item.title}`, {
          body: `${item.start_time}${item.location ? ` · ${item.location}` : ''}`,
          tag: `schedule-${item.id}`
        })
      }
    }
  })
}

/* ------------------------------ 导出 ------------------------------ */
async function exportIcs() {
  try {
    const blob = await api.exportIcs()
    const stamp = new Date().toISOString().slice(0, 10).replace(/-/g, '')
    downloadBlob(blob, `我的日程-${stamp}.ics`)
    pushToast('ICS 已导出，可导入手机/电脑日历', 'success')
  } catch (err) {
    pushToast(err.message, 'error')
  }
}

/* ------------------------------ 生命周期 ------------------------------ */
onMounted(async () => {
  // 支持 ?view=timetable 直接打开课表视图（便于分享链接与自测）
  if (new URLSearchParams(window.location.search).get('view') === 'timetable') {
    viewMode.value = 'timetable'
  }
  // 先恢复登录态：登录用户的数据范围来自账号，和匿名空间码不同
  await refreshAuth()
  await loadMeta()
  await loadSettings()
  await loadSchedules()
  reminderTimer = window.setInterval(checkReminders, 30000)
})

onBeforeUnmount(() => {
  if (reminderTimer) window.clearInterval(reminderTimer)
})
</script>

<template>
  <div class="app-shell">
    <header class="app-header">
      <div class="brand">
        <span class="brand-logo" aria-hidden="true">📅</span>
        <span>{{ appName }}</span>
      </div>
      <div class="header-meta">
        <!-- 登录后显示身份，管理员多加一个标记；未登录显示「登录」入口 -->
        <span v-if="authUser" class="badge" :class="{ 'badge-admin': authUser.role === 'admin' }">
          {{ authUser.username }} · {{ roleLabel }}
        </span>
        <span class="badge" :class="{ 'badge-muted': !llmEnabled }">
          {{ llmEnabled ? '大模型已启用' : '本地规则提取' }}
        </span>
        <span v-if="version">v{{ version }}</span>
      </div>
      <div class="header-spacer"></div>
      <div class="segmented" role="tablist">
        <button
          type="button"
          :class="{ active: viewMode === 'calendar' }"
          @click="switchView('calendar')"
        >
          月历
        </button>
        <button
          type="button"
          :class="{ active: viewMode === 'timetable' }"
          @click="switchView('timetable')"
        >
          课表
        </button>
      </div>
      <button v-if="viewMode === 'timetable'" class="btn btn-sm" type="button" @click="enterSelection">
        多选
      </button>
      <button class="btn btn-sm" type="button" @click="openSettings">
        学期设置{{ termStart ? '' : '（未设置）' }}
      </button>
      <button class="btn btn-sm space-btn" type="button" title="这是你的空间码：换设备时用它找回自己的日程" @click="openSpace">
        空间码
      </button>
      <button class="btn btn-sm" type="button" @click="enableNotifications">
        {{ notifyPermission === 'granted' ? '浏览器提醒已开启' : '开启浏览器提醒' }}
      </button>
      <button class="btn btn-sm" type="button" @click="exportIcs">导出 ICS</button>
      <button
        v-if="authUser?.role === 'admin'"
        class="btn btn-sm admin-btn"
        type="button"
        title="管理登录账号（仅管理员可见，后端同样会校验）"
        @click="adminOpen = true"
      >
        账号管理
      </button>
      <button v-if="authUser" class="btn btn-sm" type="button" title="退出登录，回到匿名空间码" @click="handleLogout">
        退出
      </button>
      <button
        v-else
        class="btn btn-sm login-btn"
        type="button"
        title="管理员入口：用管理员账号密码进入管理界面"
        @click="openLogin"
      >
        管理员
      </button>
      <button class="btn btn-primary btn-sm" type="button" @click="openCreate('', '')">＋ 新建日程</button>
    </header>

    <main class="layout">
      <aside class="sidebar">
        <ExtractPanel
          :types="types"
          :llm-enabled="llmEnabled"
          @saved="loadSchedules"
          @notify="(payload) => pushToast(payload.message, payload.type)"
        />
        <div class="panel">
          <div class="panel-body">
            <div class="hint">
              提示：点击日历中的日程可编辑；拖动或拉伸事件即可改时间；在空白时段点击拖拽可快速新建。
              提取结果会先预览，勾选后才写入日历。
            </div>
          </div>
        </div>
      </aside>

      <section class="main-area">
        <div v-if="selectionMode" class="selection-bar">
          <span class="count">已选 {{ selectedIds.length }} 项</span>
          <button class="btn btn-sm" type="button" @click="toggleSelectAll">
            {{ allSelected ? '取消全选' : '全选' }}
          </button>
          <button
            class="btn btn-sm btn-danger"
            type="button"
            :disabled="!selectedIds.length"
            @click="deleteSelected"
          >
            删除选中
          </button>
          <button class="btn btn-sm" type="button" @click="exitSelection">退出多选</button>
        </div>

        <CalendarView
          v-if="viewMode === 'calendar'"
          ref="calendar"
          :events="schedules"
          :loading="loading"
          @event-click="handleEventClick"
          @select-range="handleSelectRange"
          @event-change="handleEventChange"
          @range-change="handleRangeChange"
        />
        <!-- 课表周视图：行由数据里的实际时段生成，≥3 门课的格子折叠成「N 门课」 -->
        <TimetableBoard
          v-else
          :events="schedules"
          :selection-mode="selectionMode"
          :selected-ids="selectedIds"
          @edit="handleEventClick"
          @toggle-select="toggleSelect"
        />
      </section>
    </main>

    <ScheduleForm
      :open="formOpen"
      :schedule="editing"
      :types="types"
      :default-start="defaultRange.start"
      :default-end="defaultRange.end"
      :saving="saving"
      @close="closeForm"
      @submit="handleSubmit"
      @delete="handleDelete"
    />

    <!-- 学期设置：周次换算公历日期必须有锚点，未设置就一直是【待确认】 -->
    <div v-if="settingsOpen" class="modal-mask" @click.self="settingsOpen = false">
      <div class="modal-card">
        <h3>学期设置</h3>
        <p class="modal-hint">
          「第 1 周的周一」用于把"1-16 周"换算成具体日期。没有它，周次日期一律显示【待确认】，
          程序不会替你猜一个开学日。
        </p>
        <label class="field">
          <span>第 1 周的周一</span>
          <input v-model="termStartDraft" type="date" />
        </label>

        <label class="field">
          <span>节次时间对照（每行一条：<code>3-4 10:00-11:40</code>）</span>
          <textarea
            v-model="periodDraft"
            rows="7"
            spellcheck="false"
            placeholder="按你学校的作息填写，例如：&#10;1-2 08:00-09:40&#10;3-4 10:00-11:40&#10;5-6 14:00-15:40"
          ></textarea>
          <small class="field-hint">
            课表 PDF 只有"第 3-4 节"，没有钟点。填了这张对照表，解析时才会自动补出开始/结束时间；
            不填就一直显示【待确认】——这里不会替你猜任何时间。
          </small>
        </label>
        <p v-if="periodError" class="field-error">{{ periodError }}</p>
        <div class="modal-actions">
          <button class="btn btn-sm" type="button" @click="termStartDraft = ''">清除</button>
          <span class="modal-spacer"></span>
          <button class="btn btn-sm" type="button" @click="settingsOpen = false">取消</button>
          <button class="btn btn-primary btn-sm" type="button" :disabled="savingSettings" @click="saveTermStart">
            {{ savingSettings ? '保存中…' : '保存' }}
          </button>
        </div>
      </div>
    </div>

    <!-- 空间码：多人共用同一个网址时，各自的数据靠这串码区分 -->
    <div v-if="spaceOpen" class="modal-mask" @click.self="spaceOpen = false">
      <div class="modal-card">
        <h3>我的空间码</h3>
        <p v-if="authUser" class="modal-hint">
          你当前<strong>已登录</strong>（{{ authUser.username }} · {{ roleLabel }}），
          数据范围由账号决定，下面这串空间码<strong>暂时不生效</strong>。退出登录后它才会重新起作用。
        </p>
        <p v-else class="modal-hint">
          这个网址是公开的，但每个人的日程只属于自己：你现在的数据存在下面这串码下面。
          <strong>换手机、换浏览器、清缓存之前，先把这串码存下来</strong>，回来粘贴即可找回。
        </p>
        <label class="field">
          <span>当前空间码</span>
          <input :value="ownerKey" readonly class="space-code" @focus="$event.target.select()" />
          <small class="field-hint">
            它相当于钥匙，不是密码：谁拿到这串码，谁就能看到这个空间里的日程，别随便发群里。
          </small>
        </label>
        <label class="field">
          <span>切换到别的空间（粘贴别人给你的码，或从旧空间迁过来）</span>
          <input v-model="spaceDraft" placeholder="例如 abcd2345efgh6789" spellcheck="false" />
        </label>
        <p v-if="spaceError" class="field-error">{{ spaceError }}</p>
        <div class="modal-actions">
          <button class="btn btn-sm" type="button" @click="copySpaceCode">复制空间码</button>
          <span class="modal-spacer"></span>
          <button class="btn btn-sm" type="button" @click="spaceOpen = false">关闭</button>
          <button class="btn btn-primary btn-sm" type="button" @click="switchSpace">切换</button>
        </div>
      </div>
    </div>

    <!-- 账号管理：仅管理员可用；普通用户看不到入口，接口层也会 403 -->
    <AdminPanel
      :open="adminOpen"
      :me="authUser"
      @close="adminOpen = false"
      @notify="(payload) => pushToast(payload.message, payload.type)"
    />

    <!-- 登录弹窗：登录后数据归账号所有，管理接口还需要管理员角色 -->
    <LoginModal
      :open="loginOpen"
      :notice="loginNotice"
      :submit-handler="handleLogin"
      @close="loginOpen = false"
      @success="loginOpen = false"
    />

    <div class="toasts" aria-live="polite">
      <div v-for="toast in toasts" :key="toast.id" class="toast" :class="toast.type">
        {{ toast.message }}
      </div>
    </div>
  </div>
</template>

<style scoped>
/* 月历 / 课表 视图切换 */
.segmented {
  display: inline-flex;
  background: #eef2f9;
  border-radius: 10px;
  padding: 2px;
  gap: 2px;
}

.segmented button {
  border: none;
  background: transparent;
  border-radius: 8px;
  padding: 5px 12px;
  font-size: 12px;
  color: #475569;
  cursor: pointer;
}

.segmented button.active {
  background: #fff;
  color: #3b6cf6;
  font-weight: 600;
  box-shadow: 0 1px 3px rgba(15, 23, 42, 0.12);
}

/* 多选工具条 */
.selection-bar {
  display: flex;
  align-items: center;
  gap: 8px;
  background: #eef4ff;
  border: 1px solid #cfe0ff;
  border-radius: 10px;
  padding: 8px 10px;
  margin-bottom: 10px;
  font-size: 12px;
}

.selection-bar .count {
  font-weight: 600;
  color: #3b6cf6;
  margin-right: 4px;
}

.btn-danger {
  color: #b91c1c;
  border-color: #fecaca;
  background: #fef2f2;
}

/* 学期设置弹窗 */
.modal-mask {
  position: fixed;
  inset: 0;
  background: rgba(15, 23, 42, 0.42);
  display: flex;
  align-items: center;
  justify-content: center;
  z-index: 50;
}

.modal-card {
  width: min(420px, 92vw);
  background: #fff;
  border-radius: 14px;
  padding: 18px 20px;
  box-shadow: 0 18px 48px rgba(15, 23, 42, 0.24);
}

.modal-card h3 {
  margin: 0 0 8px;
  font-size: 15px;
}

.modal-hint {
  margin: 0 0 14px;
  color: #64748b;
  font-size: 12px;
  line-height: 1.6;
}

.modal-card .field {
  display: flex;
  flex-direction: column;
  gap: 6px;
  font-size: 12px;
  color: #475569;
}

.modal-card .field input {
  border: 1px solid #dbe2ef;
  border-radius: 8px;
  padding: 8px 10px;
  font-size: 13px;
}

.modal-card .field textarea {
  border: 1px solid #dbe2ef;
  border-radius: 8px;
  padding: 8px 10px;
  font-size: 12px;
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  line-height: 1.6;
  resize: vertical;
}

.field-hint {
  color: #94a3b8;
  font-size: 11px;
  line-height: 1.6;
}

.field-error {
  margin: 8px 0 0;
  color: #b91c1c;
  font-size: 12px;
}

.modal-actions {
  display: flex;
  align-items: center;
  gap: 8px;
  margin-top: 16px;
}

.modal-spacer {
  flex: 1;
}

/* 空间码：等宽字体，方便一眼核对/抄写 */
.space-code {
  font-family: ui-monospace, SFMono-Regular, Menlo, monospace;
  letter-spacing: 0.06em;
  background: #f6f8fc;
}

.space-btn {
  border-color: #cfe0ff;
  color: #3b6cf6;
}
</style>
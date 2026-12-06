/**
 * 日程相关的纯函数工具：表单值转换、类型配色、清洗提交载荷。
 */

/** 后端 ScheduleCreate 接受的字段（计算字段不能回传，否则 extra=forbid 会 422） */
const WRITE_FIELDS = [
  'title',
  'type',
  'start_time',
  'end_time',
  'location',
  'notes',
  'remind_enabled',
  'remind_minutes',
  'extracted_by',
  'source_snippet',
  'source_filename'
]

export function toSchedulePayload(source = {}) {
  const payload = {}
  WRITE_FIELDS.forEach((field) => {
    if (source[field] !== undefined) payload[field] = source[field]
  })
  // 空字符串统一成 null，避免后端把 "" 当成有效地点
  ;['location', 'notes', 'source_snippet', 'source_filename'].forEach((field) => {
    if (payload[field] === '') payload[field] = null
  })
  return payload
}

/** "2025-11-17T10:00:00" → "2025-11-17T10:00"（datetime-local 输入框格式） */
export function toLocalInput(value) {
  if (!value) return ''
  if (value instanceof Date) {
    const pad = (n) => String(n).padStart(2, '0')
    return `${value.getFullYear()}-${pad(value.getMonth() + 1)}-${pad(value.getDate())}T${pad(value.getHours())}:${pad(value.getMinutes())}`
  }
  return String(value).slice(0, 16)
}

/** datetime-local 的值补齐秒，保证后端 ISO 解析稳定 */
export function fromLocalInput(value) {
  if (!value) return null
  return value.length === 16 ? `${value}:00` : value
}

/** 用于展示的本地时间：2025-11-17 10:00 */
export function formatDateTime(value) {
  if (!value) return ''
  const date = value instanceof Date ? value : new Date(String(value).replace(' ', 'T'))
  if (Number.isNaN(date.getTime())) return String(value)
  const pad = (n) => String(n).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`
}

/** 类型配色：同时用于日历事件背景与列表徽章 */
export const TYPE_COLORS = {
  course: '#3b6cf6',
  homework: '#f59e0b',
  task: '#10b981',
  exam: '#ef4444',
  activity: '#a855f7',
  other: '#64748b'
}

export function typeColor(type) {
  return TYPE_COLORS[type] || TYPE_COLORS.other
}

export function typeLabel(type, types = []) {
  const found = types.find((item) => item.value === type)
  if (found) return found.label
  const fallback = { course: '课程', homework: '作业', task: '任务', exam: '考试', activity: '活动', other: '其他' }
  return fallback[type] || type
}

/** 提醒时长选项（分钟） */
export const REMIND_OPTIONS = [
  { value: 0, label: '准时提醒' },
  { value: 5, label: '提前 5 分钟' },
  { value: 10, label: '提前 10 分钟' },
  { value: 15, label: '提前 15 分钟' },
  { value: 30, label: '提前 30 分钟' },
  { value: 60, label: '提前 1 小时' },
  { value: 120, label: '提前 2 小时' },
  { value: 1440, label: '提前 1 天' },
  { value: 2880, label: '提前 2 天' },
  { value: 10080, label: '提前 1 周' }
]

/** 把提醒分钟数转成可读文案 */
export function formatRemind(minutes) {
  const found = REMIND_OPTIONS.find((item) => item.value === Number(minutes))
  if (found) return found.label
  if (minutes % 1440 === 0) return `提前 ${minutes / 1440} 天`
  if (minutes % 60 === 0) return `提前 ${minutes / 60} 小时`
  return `提前 ${minutes} 分钟`
}

/** 今日日期字符串（YYYY-MM-DD），用于提取时的基准日期 */
export function todayString() {
  const now = new Date()
  const pad = (n) => String(n).padStart(2, '0')
  return `${now.getFullYear()}-${pad(now.getMonth() + 1)}-${pad(now.getDate())}`
}

/* ---------------------------- 课表视图相关 ---------------------------- */

/** 把任意日期/时间串转成 Date；拿不到合法日期时返回 null（不猜） */
export function toDate(value) {
  if (!value) return null
  const date = value instanceof Date ? value : new Date(String(value).replace(' ', 'T'))
  return Number.isNaN(date.getTime()) ? null : date
}

/** 该日期所在周的周一 00:00 */
export function startOfWeek(value) {
  const date = toDate(value) || new Date()
  const monday = new Date(date.getFullYear(), date.getMonth(), date.getDate())
  // JS 里 getDay(): 周日=0，换算成"距周一几天"
  const offset = (monday.getDay() + 6) % 7
  monday.setDate(monday.getDate() - offset)
  return monday
}

/** 偏移若干周后的周一 */
export function addWeeks(monday, weeks) {
  const next = new Date(monday.getFullYear(), monday.getMonth(), monday.getDate())
  next.setDate(next.getDate() + weeks * 7)
  return next
}

/** YYYY-MM-DD */
export function dateOnly(value) {
  const date = toDate(value)
  if (!date) return ''
  const pad = (n) => String(n).padStart(2, '0')
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())}`
}

/** HH:mm */
export function hhmm(value) {
  const date = toDate(value)
  if (!date) return ''
  const pad = (n) => String(n).padStart(2, '0')
  return `${pad(date.getHours())}:${pad(date.getMinutes())}`
}

/**
 * 课表格子里的简写课程名：去掉 ★☆ 等装饰符，按字符截断。
 * 只在同一个格子里放得下 1-2 门课时使用；≥3 门课会整体折叠成「N 门课」。
 */
export function shortTitle(raw, limit = 6) {
  const cleaned = String(raw || '')
    .replace(/[★☆◆■□●○▲△※✦✧·\s]/g, '')
    .trim()
  if (!cleaned) return '未命名'
  const chars = Array.from(cleaned)
  return chars.length <= limit ? cleaned : `${chars.slice(0, limit).join('')}…`
}
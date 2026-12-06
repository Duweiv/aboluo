/**
 * 后端 API 封装。
 *
 * 约定：
 * - 开发环境走 Vite 代理（/api → http://127.0.0.1:8000），因此 BASE 默认为空；
 * - 生产/局域网部署时可通过 VITE_API_BASE 指向真实后端地址；
 * - 所有错误统一抛 ApiError，携带 HTTP 状态码与后端返回的字段级错误，便于表单展示。
 */

const BASE = (import.meta.env.VITE_API_BASE || '').replace(/\/$/, '')

/* ------------------------------------------------------------------ */
/* 空间码：多人共用一个后端时用它区分"这是谁的日程"                     */
/* ------------------------------------------------------------------ */
const OWNER_KEY_STORAGE = 'schedule.ownerKey'
const TOKEN_STORAGE = 'schedule.authToken'

/** 读取登录令牌（没有就返回空串，表示匿名访问） */
export function getToken() {
  try {
    return window.localStorage.getItem(TOKEN_STORAGE) || ''
  } catch {
    return ''
  }
}

export function setToken(token) {
  try {
    if (token) window.localStorage.setItem(TOKEN_STORAGE, token)
    else window.localStorage.removeItem(TOKEN_STORAGE)
  } catch {
    // 隐私模式禁用存储时忽略：本次会话内仍是匿名
  }
}

export function clearToken() {
  setToken('')
}

/** 生成一串 16 位的随机空间码（字母数字，方便口头/微信传递） */
function generateOwnerKey() {
  const alphabet = 'abcdefghijkmnpqrstuvwxyz23456789' // 去掉 l/o/0/1，避免看错
  const bytes = new Uint8Array(16)
  if (window.crypto?.getRandomValues) {
    window.crypto.getRandomValues(bytes)
  } else {
    for (let i = 0; i < bytes.length; i += 1) bytes[i] = Math.floor(Math.random() * 256)
  }
  return Array.from(bytes, (byte) => alphabet[byte % alphabet.length]).join('')
}

/** 读取本机空间码；没有就生成一个并落盘（第一次打开即拥有独立空间） */
export function getOwnerKey() {
  try {
    const saved = window.localStorage.getItem(OWNER_KEY_STORAGE)
    if (saved && /^[A-Za-z0-9_-]{4,64}$/.test(saved)) return saved
    const created = generateOwnerKey()
    window.localStorage.setItem(OWNER_KEY_STORAGE, created)
    return created
  } catch {
    // 隐私模式禁用了 localStorage：退化成匿名空间，至少不报错
    return 'anonymous'
  }
}

/** 切换空间码（例如换设备恢复、或从 old 空间迁移过来） */
export function setOwnerKey(key) {
  const cleaned = String(key || '').trim()
  if (!/^[A-Za-z0-9_-]{4,64}$/.test(cleaned)) {
    throw new Error('空间码格式不对：只允许 4-64 位字母、数字、下划线或连字符')
  }
  window.localStorage.setItem(OWNER_KEY_STORAGE, cleaned)
  return cleaned
}

export class ApiError extends Error {
  constructor(message, status, errors = []) {
    super(message)
    this.name = 'ApiError'
    this.status = status
    this.errors = errors
  }
}

/** 把后端 {detail, errors} 结构转成可读文案 */
function extractMessage(payload, fallback) {
  if (!payload) return fallback
  if (typeof payload.detail === 'string') return payload.detail
  if (payload.detail?.message) return payload.detail.message
  if (Array.isArray(payload.errors) && payload.errors.length) {
    return payload.errors
      .map((err) => `${(err.loc || []).filter((p) => p !== 'body').join('.')}：${err.msg}`)
      .join('；')
  }
  return fallback
}

async function request(path, { method = 'GET', body, headers = {}, raw = false } = {}) {
  // 每个请求都带上空间码；已登录则再带令牌（登录后服务端以账号为准，忽略空间码）。
  // 登录接口例外：登录失败也是 401，不能因为"输错密码"把当前令牌一起清掉。
  const token = getToken()
  const sendToken = Boolean(token) && !path.startsWith('/api/auth/login')
  const init = {
    method,
    headers: {
      'X-Owner-Key': getOwnerKey(),
      ...(sendToken ? { Authorization: `Bearer ${token}` } : {}),
      ...headers,
    },
  }
  if (body !== undefined) {
    init.body = body instanceof FormData ? body : JSON.stringify(body)
    if (!(body instanceof FormData)) init.headers['Content-Type'] = 'application/json'
  }

  let response
  try {
    response = await fetch(`${BASE}${path}`, init)
  } catch (err) {
    throw new ApiError('无法连接后端服务，请确认 FastAPI 已启动', 0)
  }

  if (response.status === 204) return null

  if (raw) {
    if (!response.ok) throw new ApiError(`导出失败（HTTP ${response.status}）`, response.status)
    return response.blob()
  }

  let payload = null
  try {
    payload = await response.json()
  } catch {
    payload = null
  }

  if (!response.ok) {
    if (response.status === 401 && sendToken) {
      // 令牌过期或被注销：清掉本地凭证，界面回到未登录态
      clearToken()
    }
    throw new ApiError(extractMessage(payload, `请求失败（HTTP ${response.status}）`), response.status, payload?.errors || [])
  }
  return payload
}

export const api = {
  /** 登录：成功返回 {token, user}；失败抛 ApiError（401 文案统一，不区分账号是否存在） */
  login: (username, password) => request('/api/auth/login', { method: 'POST', body: { username, password } }),

  /** 注销当前令牌；无论服务端返回什么，本地凭证都要清掉 */
  async logout() {
    try {
      await request('/api/auth/logout', { method: 'POST' })
    } finally {
      clearToken()
    }
  },

  /** 当前身份（未登录会 401） */
  me: () => request('/api/auth/me'),

  /* ---------------- 管理接口：只有管理员能过，普通用户一律 403 ---------------- */

  /** 账号列表 */
  adminListUsers: (params = {}) => {
    const search = new URLSearchParams()
    Object.entries(params).forEach(([k, v]) => {
      if (v !== undefined && v !== null && v !== '') search.append(k, v)
    })
    const query = search.toString()
    return request(`/api/admin/users${query ? `?${query}` : ''}`)
  },

  adminCreateUser: (data) => request('/api/admin/users', { method: 'POST', body: data }),

  /** 改角色 / 禁用 / 重置密码：只传需要改的字段 */
  adminUpdateUser: (id, data) => request(`/api/admin/users/${id}`, { method: 'PATCH', body: data }),

  /** 删除账号；purge=true 才连带删掉该账号的日程 */
  adminDeleteUser: (id, purge = false) =>
    request(`/api/admin/users/${id}${purge ? '?purge=true' : ''}`, { method: 'DELETE' }),

  adminStats: () => request('/api/admin/stats'),

  /** 系统元信息：类型下拉、上传限制、是否启用大模型 */
  meta: () => request('/api/meta'),

  health: () => request('/api/health'),

  /** 日程列表；start/end 用于日历按视野取数据 */
  listSchedules(params = {}) {
    const search = new URLSearchParams()
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== null && value !== '') search.append(key, value)
    })
    const query = search.toString()
    return request(`/api/schedules${query ? `?${query}` : ''}`)
  },

  createSchedule: (data) => request('/api/schedules', { method: 'POST', body: data }),

  updateSchedule: (id, data) => request(`/api/schedules/${id}`, { method: 'PATCH', body: data }),

  deleteSchedule: (id) => request(`/api/schedules/${id}`, { method: 'DELETE' }),

  bulkCreate: (items) => request('/api/schedules/bulk', { method: 'POST', body: { items } }),

  /** 批量删除，返回实际删除条数（部分 id 可能已不存在） */
  bulkDelete: (ids) => request('/api/schedules/bulk-delete', { method: 'POST', body: { ids } }),

  /** 保存前预校验，返回 {ok, errors, normalized} */
  validateSchedule: (data) => request('/api/schedules/validate', { method: 'POST', body: data }),

  /** 粘贴文本提取；save=true 时后端会直接入库 */
  extractText: (payload) => request('/api/extract/text', { method: 'POST', body: payload }),

  /** 上传 txt/docx/pdf 提取 */
  extractFile: (file, { save = false, defaultDate = '' } = {}) => {
    const form = new FormData()
    form.append('file', file)
    form.append('save', String(save))
    if (defaultDate) form.append('default_date', defaultDate)
    return request('/api/extract/file', { method: 'POST', body: form })
  },

  /** 导出 ICS（返回 Blob，由调用方触发下载） */
  exportIcs(params = {}) {
    const search = new URLSearchParams()
    Object.entries(params).forEach(([key, value]) => {
      if (value) search.append(key, value)
    })
    const query = search.toString()
    return request(`/api/schedules/export.ics${query ? `?${query}` : ''}`, { raw: true })
  },

  /**
   * 课表 PDF 解析：按坐标还原"星期列 + 节次"，返回待核对表格。
   *
   * 为什么单独一个接口：课表 PDF 的星期信息只存在于绘制坐标里，
   * 走 /api/extract/file 的通用文本提取会丢失列信息，产出错误日期。
   *
   * @param {File} file 教务系统导出的课表 PDF
   * @param {Record<number, [string, string]>|null} periodMap 节次→钟点对照；不传则时间为待确认
   */
  parseTimetable: (file, periodMap = null) => {
    const form = new FormData()
    form.append('file', file)
    if (periodMap && Object.keys(periodMap).length) {
      form.append('period_map', JSON.stringify(periodMap))
    }
    return request('/api/extract/timetable', { method: 'POST', body: form })
  },

  /** 应用配置：第 1 周起始日期（未配置时周次一律【待确认】） */
  getSettings: () => request('/api/settings'),

  updateSettings: (payload) => request('/api/settings', { method: 'PUT', body: payload }),

  /** 把核对过的课表行按"周次 × 星期 × 钟点"展开成具体日程 */
  importTimetable: (payload) => request('/api/timetable/import', { method: 'POST', body: payload })
}

/** 触发浏览器下载 Blob */
export function downloadBlob(blob, filename) {
  const url = URL.createObjectURL(blob)
  const anchor = document.createElement('a')
  anchor.href = url
  anchor.download = filename
  document.body.appendChild(anchor)
  anchor.click()
  anchor.remove()
  URL.revokeObjectURL(url)
}
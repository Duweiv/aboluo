<script setup>
/**
 * 提取面板：粘贴文本 / 上传文件 / 课表 PDF，三种入口共用一块面板。
 *
 * 为什么合并：课表 PDF 也是一种"上传文件"，单独再开一块面板会出现两个上传入口，
 * 用户还得先判断该点哪个。这里按输入形态分成三个页签，入口只有一个。
 *
 * 三种输入都遵循同一条原则：先预览、勾选、确认后才入库。
 */
import { computed, ref, watch } from 'vue'
import TimetableImport from './TimetableImport.vue'
import { api } from '../api/client'
import { formatDateTime, toSchedulePayload, typeColor, typeLabel, todayString } from '../utils/schedule'

const props = defineProps({
  types: { type: Array, default: () => [] },
  llmEnabled: { type: Boolean, default: false }
})

const emit = defineEmits(['saved', 'notify'])

const mode = ref('text') // text | file | timetable
const text = ref('')
const baseDate = ref(todayString())
const file = ref(null)
const dragging = ref(false)
const busy = ref(false)
const result = ref(null)
const selected = ref(new Set())
const errorMessage = ref('')

const acceptTypes = '.txt,.docx,.pdf'

/* ---------------- 识别后清空粘贴区（用户偏好） ---------------- */
const CLEAR_PREF_KEY = 'schedule.clearPasteOnSuccess'

function readClearPref() {
  try {
    const raw = window.localStorage.getItem(CLEAR_PREF_KEY)
    return raw === null ? null : raw === '1'
  } catch {
    return null
  }
}

/** null = 还没问过；true/false = 用户已选择并保存 */
const clearPref = ref(readClearPref())
const askClear = ref(false)

function saveClearPref(value) {
  clearPref.value = value
  askClear.value = false
  try {
    window.localStorage.setItem(CLEAR_PREF_KEY, value ? '1' : '0')
  } catch {
    // 隐私模式下 localStorage 可能不可用：本次会话仍生效，只是记不住
  }
  notify(value ? '已开启：识别完成后自动清空粘贴区' : '已关闭：识别完成后保留原文', 'success')
}

// 用户一开始录入文本就问一次；默认是关的，不打扰第二次
watch(text, (value) => {
  if (value.trim() && clearPref.value === null && !askClear.value) askClear.value = true
})

/** 识别成功后按用户偏好处理粘贴区 */
function afterSuccess(payload) {
  if (!payload?.items?.length) return
  if (clearPref.value === true && text.value) {
    text.value = ''
    notify('识别完成，已清空粘贴区', 'info')
  }
}

const canSubmit = computed(() => {
  if (busy.value) return false
  if (mode.value === 'timetable') return false
  if (mode.value === 'file') return Boolean(file.value)
  return text.value.trim().length > 0
})

const selectedCount = computed(() => selected.value.size)
const allSelected = computed(
  () => Boolean(result.value?.items?.length) && selected.value.size === result.value.items.length
)

function notify(message, type = 'info') {
  emit('notify', { message, type })
}

function switchMode(next) {
  mode.value = next
  errorMessage.value = ''
}

function pickFile() {
  document.getElementById('extract-file-input')?.click()
}

function onFileChange(event) {
  const chosen = event.target.files?.[0]
  if (chosen) setFile(chosen)
  event.target.value = '' // 允许重复选择同一个文件
}

function onDrop(event) {
  dragging.value = false
  const dropped = event.dataTransfer?.files?.[0]
  if (dropped) setFile(dropped)
}

function setFile(chosen) {
  const name = chosen.name.toLowerCase()
  if (!acceptTypes.split(',').some((ext) => name.endsWith(ext))) {
    errorMessage.value = '仅支持 .txt / .docx / 文本型 .pdf 文件'
    return
  }
  if (chosen.size > 8 * 1024 * 1024) {
    errorMessage.value = '文件超过 8MB，请拆分后再上传'
    return
  }
  errorMessage.value = ''
  file.value = chosen
}

/** 把后端返回的候选项默认全部勾选 */
function applyResult(payload) {
  result.value = payload
  selected.value = new Set(payload.items.map((_, index) => index))
  if (!payload.items.length) {
    errorMessage.value = '没有识别到日程，请检查文本是否包含日期/时间信息'
  }
}

function toggle(index) {
  const next = new Set(selected.value)
  if (next.has(index)) next.delete(index)
  else next.add(index)
  selected.value = next
}

function toggleAll() {
  if (allSelected.value) selected.value = new Set()
  else selected.value = new Set(result.value.items.map((_, index) => index))
}

async function runExtract(saveDirectly = false) {
  errorMessage.value = ''
  if (!canSubmit.value) return
  busy.value = true
  result.value = null
  try {
    const payload =
      mode.value === 'text'
        ? await api.extractText({ text: text.value, save: saveDirectly, default_date: baseDate.value || null })
        : await api.extractFile(file.value, { save: saveDirectly, defaultDate: baseDate.value })

    if (saveDirectly) {
      notify(`已提取并保存 ${payload.saved.length} 条日程`, 'success')
      emit('saved')
      // 保存后直接跳到预览，方便用户核对
      applyResult({ ...payload, items: payload.saved, saved: [] })
      afterSuccess(payload)
      return
    }

    applyResult(payload)
    afterSuccess(payload)
    if (payload.stats?.engine === 'heuristic') {
      notify('当前使用本地规则提取，结果仅供参考', 'info')
    }
  } catch (err) {
    errorMessage.value = err.message || '提取失败'
  } finally {
    busy.value = false
  }
}

/** 保存勾选的候选项 */
async function saveSelected() {
  if (!result.value || !selectedCount.value) return
  const items = result.value.items
    .filter((_, index) => selected.value.has(index))
    .map((item) => toSchedulePayload(item))

  busy.value = true
  try {
    const created = await api.bulkCreate(items)
    notify(`已保存 ${created.length} 条日程`, 'success')
    result.value = null
    selected.value = new Set()
    emit('saved')
  } catch (err) {
    errorMessage.value = err.message || '保存失败'
  } finally {
    busy.value = false
  }
}

function dropItemFromPreview(index) {
  const items = result.value.items.filter((_, idx) => idx !== index)
  applyResult({ ...result.value, items })
}

const engineLabel = computed(() => {
  const stats = result.value?.stats
  if (!stats) return ''
  if (stats.engine === 'llm') return `大模型（${stats.model || '未知模型'}）`
  return '本地规则引擎'
})
</script>

<template>
  <section class="panel">
    <div class="panel-head">
      <span class="panel-title">提取日程</span>
      <div class="header-spacer"></div>
      <span class="badge" :class="{ 'badge-muted': !llmEnabled }">
        {{ llmEnabled ? 'AI 模式' : '规则模式' }}
      </span>
    </div>

    <div class="panel-body">
      <div class="tab-switch">
        <button :class="{ active: mode === 'text' }" type="button" @click="switchMode('text')">粘贴文本</button>
        <button :class="{ active: mode === 'file' }" type="button" @click="switchMode('file')">上传文件</button>
        <button :class="{ active: mode === 'timetable' }" type="button" @click="switchMode('timetable')">
          课表 PDF
        </button>
      </div>

      <template v-if="mode === 'text'">
        <textarea
          v-model="text"
          class="textarea"
          placeholder="粘贴课程表、作业通知、会议安排……&#10;例如：&#10;高等数学 周一 第3-4节 教学楼A301&#10;操作系统作业3 截止 11月20日 23:59"
        ></textarea>
        <div class="hint" style="margin-top: 6px">
          支持相对日期（今天/明天/下周一）、节次（第3-4节）、时间区间与截止时间。
        </div>

        <!-- 第一次录入文本时问一次；默认关闭，选择后记住 -->
        <div v-if="askClear" class="ask-clear">
          <span>识别完成后要自动清空粘贴区吗？</span>
          <button class="btn btn-sm btn-primary" type="button" @click="saveClearPref(true)">开启</button>
          <button class="btn btn-sm" type="button" @click="saveClearPref(false)">不用，保持原文</button>
        </div>
        <label v-else class="clear-toggle">
          <input
            type="checkbox"
            :checked="clearPref === true"
            @change="saveClearPref($event.target.checked)"
          />
          识别完成后清空粘贴区（默认关闭）
        </label>
      </template>

      <template v-else-if="mode === 'file'">
        <div
          class="dropzone"
          :class="{ dragging }"
          role="button"
          tabindex="0"
          @click="pickFile"
          @keydown.enter.prevent="pickFile"
          @keydown.space.prevent="pickFile"
          @dragover.prevent="dragging = true"
          @dragleave.prevent="dragging = false"
          @drop.prevent="onDrop"
        >
          <strong>点击选择文件，或拖拽到这里</strong>
          <span>支持 .txt / .docx / 可复制的 .pdf（≤ 8MB）</span>
        </div>
        <input
          id="extract-file-input"
          type="file"
          :accept="acceptTypes"
          style="display: none"
          @change="onFileChange"
        />
        <div v-if="file" class="file-chip">
          <span class="badge badge-muted">已选择</span>
          <span style="flex: 1; word-break: break-all">{{ file.name }}</span>
          <button class="btn btn-ghost btn-sm" type="button" @click="file = null">移除</button>
        </div>
      </template>

      <template v-else-if="mode === 'timetable'">
        <TimetableImport @notify="(payload) => notify(payload.message, payload.type)" @saved="emit('saved')" />
      </template>

      <!-- 基准日期、提取按钮只对文本/文件有意义，课表页签隐藏 -->
      <template v-if="mode !== 'timetable'">
        <div class="field" style="margin-top: 12px">
          <label class="label" for="base-date">基准日期（文本缺少年份/日期时使用）</label>
          <input id="base-date" v-model="baseDate" class="input" type="date" />
        </div>

        <div class="extract-actions">
          <button class="btn btn-primary" type="button" :disabled="!canSubmit" @click="runExtract(false)">
            <span v-if="busy" class="spinner"></span>
            提取预览
          </button>
          <button class="btn" type="button" :disabled="!canSubmit" @click="runExtract(true)">
            提取并保存
          </button>
        </div>
      </template>

      <div v-if="errorMessage" class="alert alert-error" style="margin-top: 12px" role="alert">
        {{ errorMessage }}
      </div>

      <!-- 提取结果 -->
      <div v-if="result" class="result-block">
        <div class="divider"></div>
        <div class="result-head">
          <div>
            <span class="badge">{{ engineLabel }}</span>
            <span class="result-count" style="margin-left: 8px">
              {{ result.items.length }} 条 · {{ result.stats?.elapsed_ms ?? 0 }}ms
            </span>
          </div>
          <button
            v-if="result.items.length"
            class="btn btn-ghost btn-sm"
            type="button"
            @click="toggleAll"
          >
            {{ allSelected ? '取消全选' : '全选' }}
          </button>
        </div>

        <div v-if="result.warnings?.length" class="alert alert-warning" style="margin-bottom: 10px">
          <div v-for="(warning, index) in result.warnings" :key="index">· {{ warning }}</div>
        </div>

        <div v-if="result.items.length" class="item-list">
          <div
            v-for="(item, index) in result.items"
            :key="index"
            class="item-card"
            :class="{ selected: selected.has(index) }"
          >
            <input
              type="checkbox"
              :checked="selected.has(index)"
              :aria-label="`选择 ${item.title}`"
              @change="toggle(index)"
            />
            <div class="item-main">
              <div class="item-title">{{ item.title }}</div>
              <div class="item-sub">
                <span>
                  <i class="type-dot" :style="{ background: typeColor(item.type), display: 'inline-block' }"></i>
                  {{ typeLabel(item.type, types) }}
                </span>
                <span>{{ formatDateTime(item.start_time) }} ~ {{ formatDateTime(item.end_time) }}</span>
                <span v-if="item.location">📍 {{ item.location }}</span>
                <span v-if="item.remind_enabled">🔔 {{ item.remind_minutes }} 分钟前</span>
              </div>
            </div>
            <button class="btn btn-ghost btn-sm" type="button" aria-label="移除" @click="dropItemFromPreview(index)">
              ✕
            </button>
          </div>
        </div>

        <div v-if="result.rejected?.length" class="alert alert-warning" style="margin-top: 10px">
          <div v-for="(item, index) in result.rejected" :key="index">
            · 已跳过：{{ item.reason }}
          </div>
        </div>

        <button
          v-if="result.items.length"
          class="btn btn-primary btn-block"
          style="margin-top: 12px"
          type="button"
          :disabled="busy || !selectedCount"
          @click="saveSelected"
        >
          保存选中的 {{ selectedCount }} 条日程
        </button>
      </div>
    </div>
  </section>
</template>
<style scoped>
/* 第一次录入文本时的"是否自动清空"询问，只出现一次 */
.ask-clear {
  display: flex;
  align-items: center;
  gap: 8px;
  flex-wrap: wrap;
  margin-top: 8px;
  padding: 8px 10px;
  border: 1px solid #cfe0ff;
  background: #eef4ff;
  border-radius: 10px;
  font-size: 12px;
  color: #334155;
}

.clear-toggle {
  display: flex;
  align-items: center;
  gap: 6px;
  margin-top: 8px;
  font-size: 12px;
  color: #64748b;
  cursor: pointer;
  user-select: none;
}

.clear-toggle input {
  accent-color: #3b6cf6;
}
</style>
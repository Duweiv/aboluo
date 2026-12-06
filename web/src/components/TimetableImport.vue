<script setup>
/**
 * 课表 PDF 解析面板。
 *
 * 与"文本提取"分开的原因：课表的星期信息只存在于 PDF 的坐标里，
 * 走通用文本提取会丢掉列信息，把课排到错误的日期上。
 *
 * 这里只做**解析 + 核对**：解析结果以"待确认"标注缺失字段，确认无误后
 * 再由用户补齐时间/周次锚点，才谈入库。不猜、不默认、不自动写入。
 */
import { computed, onMounted, ref } from 'vue'
import { api } from '../api/client'

const emit = defineEmits(['notify', 'saved'])

const fileInput = ref(null)
const parsing = ref(false)
const result = ref(null)
const fileName = ref('')

/** 第 1 周起始日期（后端设置）；为空表示还没配，无法展开周次 */
const termStart = ref(null)
const importing = ref(false)
const importResult = ref(null)

onMounted(async () => {
  try {
    const settings = await api.getSettings()
    termStart.value = settings.term_start_date || null
  } catch {
    termStart.value = null
  }
})

/** 某一行是否具备入库条件（时间/星期/周次齐全） */
function rowReady(row) {
  const hasTime = row.start_time && row.end_time
  const hasWeek = row.week_start != null && row.week_end != null
  return Boolean(hasTime && hasWeek && row.weekday)
}

const readyCount = computed(() => (result.value?.rows || []).filter(rowReady).length)
const blockedCount = computed(() => (result.value?.rows || []).length - readyCount.value)
const canImport = computed(() => readyCount.value > 0 && Boolean(termStart.value))

/**
 * 把核对过的行提交给后端展开入库。
 * 只提交接口允许的字段（后端 extra=forbid，多传会 422）。
 */
async function importToCalendar() {
  if (!result.value?.rows?.length) return
  if (!termStart.value) {
    emit('notify', { message: '请先在「学期设置」里填写第 1 周的周一', type: 'error' })
    return
  }

  const rows = result.value.rows
    .filter(rowReady)
    .map((row) => ({
      title: row.title,
      weekday: row.weekday,
      weeks_text: row.weeks_text,
      week_start: row.week_start,
      week_end: row.week_end,
      week_parity: row.week_parity,
      start_time: row.start_time,
      end_time: row.end_time,
      location: row.location,
      teacher: row.teacher,
      teaching_class: row.teaching_class
    }))
  if (!rows.length) return

  importing.value = true
  try {
    const outcome = await api.importTimetable({ rows, source_filename: fileName.value || null })
    importResult.value = outcome
    emit('saved')
    const parts = [`已写入 ${outcome.created} 条`]
    if (outcome.duplicates) parts.push(`跳过重复 ${outcome.duplicates} 条`)
    if (outcome.skipped?.length) parts.push(`未导入 ${outcome.skipped.length} 门`)
    emit('notify', { message: parts.join('，'), type: 'success' })
  } catch (err) {
    emit('notify', { message: err.message, type: 'error' })
  } finally {
    importing.value = false
  }
}

const PENDING_LABELS = {
  weekday: '星期',
  period: '节次',
  weeks: '周次',
  start_time: '开始时间',
  end_time: '结束时间',
  location: '教室',
  teacher: '教师'
}

function pickFile() {
  fileInput.value?.click()
}

async function onFileChange(event) {
  const file = event.target.files?.[0]
  event.target.value = '' // 允许重复选择同一个文件
  if (!file) return
  if (!file.name.toLowerCase().endsWith('.pdf')) {
    emit('notify', { message: '课表解析目前只支持 PDF', type: 'error' })
    return
  }

  parsing.value = true
  fileName.value = file.name
  importResult.value = null
  try {
    // 重新解析前刷新学期设置：用户可能刚在设置里补了节次对照
    const settings = await api.getSettings()
    termStart.value = settings.term_start_date || null
    const data = await api.parseTimetable(file)
    result.value = data
    const count = data.rows?.length || 0
    emit('notify', {
      message: count ? `解析出 ${count} 门课，请核对后使用` : '没有解析出课程，请检查 PDF 版式',
      type: count ? 'success' : 'error'
    })
  } catch (err) {
    result.value = null
    emit('notify', { message: err.message, type: 'error' })
  } finally {
    parsing.value = false
  }
}

/** 待确认字段 → 人类可读文案 */
function pendingText(pending = []) {
  return pending.map((key) => PENDING_LABELS[key] || key).join('、')
}

function parityText(row) {
  if (row.week_parity === 'odd') return '单'
  if (row.week_parity === 'even') return '双'
  return ''
}

function weeksText(row) {
  if (row.week_start == null || row.week_end == null) return '【待确认】'
  return `${row.week_start}-${row.week_end}周${parityText(row) ? `(${parityText(row)})` : ''}`
}

/**
 * 把核对表格复制成纯文本，方便贴到别处或与教务系统逐条对照。
 * 缺的字段原样保留【待确认】，不补默认值。
 */
async function copyTable() {
  const rows = result.value?.rows || []
  if (!rows.length) return
  const lines = ['星期\t节次\t课程\t周次\t教室\t教师\t时间']
  rows.forEach((row) => {
    lines.push(
      [
        row.weekday_label || '【待确认】',
        row.period_label || '【待确认】',
        row.title,
        weeksText(row),
        row.location || '【待确认】',
        row.teacher || '【待确认】',
        row.start_time && row.end_time ? `${row.start_time}-${row.end_time}` : '【待确认】'
      ].join('\t')
    )
  })
  try {
    await navigator.clipboard.writeText(lines.join('\n'))
    emit('notify', { message: '表格已复制到剪贴板', type: 'success' })
  } catch {
    emit('notify', { message: '浏览器拒绝了剪贴板访问', type: 'error' })
  }
}

function clearResult() {
  result.value = null
  fileName.value = ''
}
</script>

<template>
  <!-- 作为「提取日程」面板的第三个页签嵌入，不再单独占一块面板（避免与"上传文件"重复） -->
  <div class="timetable-tab">
    <p class="hint">
      教务系统导出的课表是网格，星期只存在于坐标里；粘贴文本会丢列信息，所以课表必须走这里上传 PDF。
      <template v-if="fileName">当前文件：{{ fileName }}</template>
    </p>

    <input
      ref="fileInput"
      type="file"
      accept="application/pdf,.pdf"
      class="hidden-input"
      @change="onFileChange"
    />

    <div class="row">
        <button class="btn btn-primary btn-sm" type="button" :disabled="parsing" @click="pickFile">
          {{ parsing ? '解析中…' : '选择课表 PDF' }}
        </button>
        <button v-if="result" class="btn btn-sm" type="button" @click="copyTable">复制表格</button>
        <button v-if="result" class="btn btn-sm" type="button" @click="clearResult">清空</button>
      </div>

      <div v-if="result?.warnings?.length" class="warnings">
        <div v-for="(warning, index) in result.warnings" :key="index">⚠ {{ warning }}</div>
      </div>

      <div v-if="result?.rows?.length" class="table-wrap">
        <table class="parse-table">
          <thead>
            <tr>
              <th>星期</th>
              <th>节次</th>
              <th>课程</th>
              <th>周次</th>
              <th>教室</th>
              <th>教师</th>
              <th>时间</th>
            </tr>
          </thead>
          <tbody>
            <tr v-for="(row, index) in result.rows" :key="index">
              <td>{{ row.weekday_label }}</td>
              <td>{{ row.period_label }}</td>
              <td class="title-cell">{{ row.title }}</td>
              <td>{{ weeksText(row) }}</td>
              <td>{{ row.location || '【待确认】' }}</td>
              <td>{{ row.teacher || '【待确认】' }}</td>
              <td>{{ row.start_time && row.end_time ? `${row.start_time}-${row.end_time}` : '【待确认】' }}</td>
            </tr>
          </tbody>
        </table>
        <p class="hint">
          共 {{ result.rows.length }} 门课 · {{ result.page_count }} 页。
          <template v-if="result.rows.some((row) => row.pending?.length)">
            待确认字段：
            {{
              [...new Set(result.rows.flatMap((row) => row.pending || []))]
                .map((key) => PENDING_LABELS[key] || key)
                .join('、')
            }}——这些信息原文里没有，需要你补充后才会入库。
          </template>
        </p>

        <!-- 时间补齐 + 展开导入：缺什么就说缺什么，不凑数据 -->
        <div class="import-box">
          <div class="import-line">
            <span>可导入 <strong>{{ readyCount }}</strong> 门</span>
            <span v-if="blockedCount" class="blocked">· {{ blockedCount }} 门缺时间/星期/周次，会跳过</span>
          </div>
          <p v-if="!termStart" class="import-warn">
            还没设置「第 1 周的周一」，无法把周次换算成日期 —— 请先在顶栏「学期设置」里填写。
          </p>
          <p v-else-if="readyCount === 0" class="import-warn">
            没有可导入的行：课表只标了节次，需要先在「学期设置」里填写节次时间对照（如
            <code>3-4 10:00-11:40</code>），再点「选择课表 PDF」重新解析。
          </p>
          <button
            class="btn btn-primary btn-sm"
            type="button"
            :disabled="!canImport || importing"
            @click="importToCalendar"
          >
            {{ importing ? '导入中…' : `导入到日历（${readyCount} 门）` }}
          </button>
        </div>

        <div v-if="importResult" class="import-result">
          <div>
            写入 <strong>{{ importResult.created }}</strong> 条日程；重复跳过
            {{ importResult.duplicates }} 条；展开共
            {{ importResult.occurrences }} 次。
          </div>
          <ul v-if="importResult.skipped?.length">
            <li v-for="(item, index) in importResult.skipped" :key="index">
              {{ item.title }}：{{ item.reason }}
            </li>
          </ul>
        </div>
    </div>
  </div>
</template>

<style scoped>
.hidden-input {
  display: none;
}

.row {
  display: flex;
  gap: 8px;
  flex-wrap: wrap;
  margin-bottom: 10px;
}

.warnings {
  background: #fffbeb;
  border: 1px solid #fde68a;
  color: #92400e;
  border-radius: 10px;
  padding: 8px 10px;
  font-size: 12px;
  line-height: 1.6;
  margin-bottom: 10px;
}

.table-wrap {
  overflow: auto;
  max-height: 320px;
  border: 1px solid #e3e8f2;
  border-radius: 10px;
}

.parse-table {
  width: 100%;
  border-collapse: collapse;
  font-size: 12px;
}

.parse-table th,
.parse-table td {
  border-bottom: 1px solid #eef1f7;
  padding: 6px 8px;
  text-align: left;
  white-space: nowrap;
}

.parse-table th {
  position: sticky;
  top: 0;
  background: #f8fafc;
  color: #475569;
  z-index: 1;
}

.parse-table .title-cell {
  white-space: normal;
  min-width: 140px;
}

.import-box {
  border: 1px dashed #c7d7f5;
  border-radius: 10px;
  padding: 10px;
  margin-top: 10px;
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.import-line {
  font-size: 12px;
  color: #475569;
}

.import-line .blocked {
  color: #b45309;
}

.import-warn {
  margin: 0;
  font-size: 12px;
  color: #92400e;
  background: #fffbeb;
  border: 1px solid #fde68a;
  border-radius: 8px;
  padding: 6px 8px;
  line-height: 1.6;
}

.import-result {
  margin-top: 10px;
  font-size: 12px;
  color: #166534;
  background: #f0fdf4;
  border: 1px solid #bbf7d0;
  border-radius: 10px;
  padding: 8px 10px;
  line-height: 1.7;
}

.import-result ul {
  margin: 6px 0 0;
  padding-left: 16px;
  color: #92400e;
}
</style>
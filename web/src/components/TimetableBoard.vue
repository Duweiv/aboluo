<script setup>
/**
 * 课表周视图：7 列（周一…周日）× 以数据中出现的时段为行。
 *
 * 两条硬规则：
 * 1. 行**不来自固定课表**，而是"数据里实际出现过的开始/结束时刻"——解析出 10:05 就排 10:05，
 *    绝不把"第 3-4 节"折算成 10:00 之类的默认时间；
 * 2. 同一格 ≥3 门课时只显示「N 门课」，点开看全部；<3 门才显示简写课程名，
 *    否则窄格里堆满文字完全不可读。
 */
import { computed, ref } from 'vue'
import {
  addWeeks,
  dateOnly,
  hhmm,
  shortTitle,
  startOfWeek,
  toDate,
  typeColor
} from '../utils/schedule'

const props = defineProps({
  events: { type: Array, default: () => [] },
  selectionMode: { type: Boolean, default: false },
  selectedIds: { type: Array, default: () => [] }
})

const emit = defineEmits(['edit', 'toggle-select'])

/** 折叠阈值：达到或超过这个数量就只显示「N 门课」 */
const COLLAPSE_THRESHOLD = 3

const weekStart = ref(startOfWeek(new Date()))
const detail = ref(null) // 展开的格子：{ label, items }

const WEEK_LABELS = ['周一', '周二', '周三', '周四', '周五', '周六', '周日']

const days = computed(() =>
  Array.from({ length: 7 }, (_, index) => {
    const date = new Date(weekStart.value)
    date.setDate(date.getDate() + index)
    return date
  })
)

const todayKey = dateOnly(new Date())

/** 本周内的日程（按 start_time 落位） */
const weekEvents = computed(() => {
  const end = addWeeks(weekStart.value, 1).getTime()
  return props.events
    .map((item) => ({ item, at: toDate(item.start_time) }))
    .filter((entry) => entry.at && entry.at.getTime() >= weekStart.value.getTime() && entry.at.getTime() < end)
})

/** 行标签：用"开始-结束"原文展示，避免结束时间不同的日程被合并成一行 */
const rows = computed(() => {
  const map = new Map()
  weekEvents.value.forEach(({ item, at }) => {
    const startText = hhmm(item.start_time)
    const endText = hhmm(item.end_time)
    const key = `${startText}|${endText}`
    if (!map.has(key)) map.set(key, { key, startText, endText })
  })
  return [...map.values()].sort((a, b) =>
    a.startText === b.startText ? a.endText.localeCompare(b.endText) : a.startText.localeCompare(b.startText)
  )
})

/** 每一行 × 每一天的日程集合 */
const grid = computed(() => {
  const byRow = new Map()
  rows.value.forEach((row) => byRow.set(row.key, Array.from({ length: 7 }, () => [])))
  weekEvents.value.forEach(({ item }) => {
    const key = `${hhmm(item.start_time)}|${hhmm(item.end_time)}`
    const column = (toDate(item.start_time).getDay() + 6) % 7
    if (byRow.has(key)) byRow.get(key)[column].push(item)
  })
  return byRow
})

const rangeLabel = computed(() => {
  const from = days.value[0]
  const to = days.value[6]
  const fmt = (date, withYear) =>
    `${withYear ? `${date.getFullYear()}年` : ''}${date.getMonth() + 1}月${date.getDate()}日`
  const crossYear = from.getFullYear() !== to.getFullYear()
  return `${fmt(from, true)} - ${fmt(to, crossYear)}`
})

function isToday(date) {
  return dateOnly(date) === todayKey
}

function itemsAt(rowKey, column) {
  return grid.value.get(rowKey)?.[column] || []
}

function itemSelected(item) {
  return props.selectedIds.includes(item.id)
}

function itemTitle(item) {
  const time = `${hhmm(item.start_time)}-${hhmm(item.end_time)}`
  return item.location ? `${item.title}｜${time}｜${item.location}` : `${item.title}｜${time}`
}

/** 格子里的地点文案：原文没有教室时明写「地点待确认」，不留空 */
function locText(item) {
  return (item.location || '').trim() || '地点待确认'
}

function locMissing(item) {
  return !(item.location || '').trim()
}

/** 折叠格里各门课的地点去重后串成一行，同教室只出现一次 */
function locSummary(items) {
  const seen = []
  items.forEach((item) => {
    const loc = locText(item)
    if (!seen.includes(loc)) seen.push(loc)
  })
  return seen.join(' / ')
}

function handleItem(item) {
  if (props.selectionMode) emit('toggle-select', item)
  else emit('edit', item)
}

function openDetail(row, column) {
  const items = itemsAt(row.key, column)
  if (!items.length) return
  detail.value = { label: `${WEEK_LABELS[column]} ${row.startText}-${row.endText}`, items }
}

function shiftWeek(weeks) {
  weekStart.value = addWeeks(weekStart.value, weeks)
}

function goThisWeek() {
  weekStart.value = startOfWeek(new Date())
}

function detailItemSelected(item) {
  return props.selectedIds.includes(item.id)
}

function toggleInDetail(item) {
  emit('toggle-select', item)
}
</script>

<template>
  <section class="board">
    <div class="board-head">
      <button class="btn btn-sm" type="button" @click="shiftWeek(-1)">‹ 上一周</button>
      <span class="board-range">{{ rangeLabel }}</span>
      <button class="btn btn-sm" type="button" @click="goThisWeek">本周</button>
      <button class="btn btn-sm" type="button" @click="shiftWeek(1)">下一周 ›</button>
    </div>

    <div class="board-scroll">
      <table class="board-table">
        <thead>
          <tr>
            <th class="time-col">时段</th>
            <th
              v-for="(date, index) in days"
              :key="index"
              :class="{ 'is-today': isToday(date) }"
            >
              <div>{{ WEEK_LABELS[index] }}</div>
              <div class="date">{{ date.getMonth() + 1 }}/{{ date.getDate() }}</div>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr v-for="row in rows" :key="row.key">
            <td class="time-col">{{ row.startText }}<span class="dash">-</span>{{ row.endText }}</td>
            <td
              v-for="(date, column) in days"
              :key="column"
              :class="{ 'is-today': isToday(date) }"
            >
              <!-- ≥3 门课：主行显示数量，但地点照样摊在明面上，不用点开 -->
              <button
                v-if="itemsAt(row.key, column).length >= COLLAPSE_THRESHOLD"
                class="cell cell-collapsed"
                type="button"
                @click="openDetail(row, column)"
              >
                <span class="cell-count">{{ itemsAt(row.key, column).length }} 门课</span>
                <span class="cell-locs">{{ locSummary(itemsAt(row.key, column)) }}</span>
              </button>

              <!-- <3 门课：简写课程名 + 完整地点，两行都可见 -->
              <div v-else-if="itemsAt(row.key, column).length" class="cell-stack">
                <button
                  v-for="item in itemsAt(row.key, column)"
                  :key="item.id"
                  class="cell"
                  :class="{ 'is-selected': itemSelected(item) }"
                  :style="{ borderColor: typeColor(item.type), background: `${typeColor(item.type)}1f` }"
                  type="button"
                  :title="itemTitle(item)"
                  @click="handleItem(item)"
                >
                  <span class="cell-title">
                    <span v-if="selectionMode" class="tick">{{ itemSelected(item) ? '✓' : '○' }}</span>
                    {{ shortTitle(item.title) }}
                  </span>
                  <span class="cell-loc" :class="{ 'is-missing': locMissing(item) }">{{ locText(item) }}</span>
                </button>
              </div>
            </td>
          </tr>
          <tr v-if="!rows.length">
            <td class="empty" colspan="8">本周没有日程</td>
          </tr>
        </tbody>
      </table>
    </div>

    <!-- 折叠格子的详情：一门课都不能藏 -->
    <div v-if="detail" class="detail-mask" @click.self="detail = null">
      <div class="detail-card">
        <header>
          <strong>{{ detail.label }}</strong>
          <span class="count">{{ detail.items.length }} 门课</span>
          <button class="btn btn-sm" type="button" @click="detail = null">关闭</button>
        </header>
        <ul>
          <li v-for="item in detail.items" :key="item.id">
            <span class="dot" :style="{ background: typeColor(item.type) }"></span>
            <div class="body">
              <div class="title">{{ item.title }}</div>
              <div class="meta">
                {{ hhmm(item.start_time) }}-{{ hhmm(item.end_time) }}
                <template v-if="item.location"> · {{ item.location }}</template>
                <template v-if="item.remind_enabled"> · 提前 {{ item.remind_minutes }} 分钟提醒</template>
              </div>
            </div>
            <button
              v-if="selectionMode"
              class="btn btn-sm"
              type="button"
              @click="toggleInDetail(item)"
            >
              {{ detailItemSelected(item) ? '已选' : '选择' }}
            </button>
            <button v-else class="btn btn-sm" type="button" @click="detail = null; emit('edit', item)">
              编辑
            </button>
          </li>
        </ul>
      </div>
    </div>
  </section>
</template>

<style scoped>
.board {
  display: flex;
  flex-direction: column;
  gap: 12px;
  height: 100%;
}

.board-head {
  display: flex;
  align-items: center;
  gap: 8px;
}

.board-range {
  font-weight: 600;
  font-size: 14px;
  margin: 0 4px;
}

.board-scroll {
  overflow: auto;
  border: 1px solid #e3e8f2;
  border-radius: 12px;
  background: #fff;
}

.board-table {
  width: 100%;
  border-collapse: collapse;
  table-layout: fixed;
  min-width: 720px;
}

.board-table th,
.board-table td {
  border-bottom: 1px solid #eef1f7;
  border-right: 1px solid #eef1f7;
  padding: 4px;
  vertical-align: top;
  font-size: 12px;
  text-align: center;
}

.board-table th {
  padding: 8px 4px;
  background: #f8fafc;
  font-weight: 600;
  color: #475569;
}

.board-table th .date {
  font-weight: 400;
  color: #94a3b8;
  font-size: 11px;
}

.board-table .time-col {
  width: 74px;
  color: #64748b;
  font-variant-numeric: tabular-nums;
  white-space: nowrap;
  vertical-align: middle;
}

.board-table .time-col .dash {
  margin: 0 1px;
}

.is-today {
  background: #eef4ff;
}

.cell {
  display: block;
  width: 100%;
  border: 1px solid transparent;
  border-radius: 6px;
  padding: 3px 4px;
  font-size: 11px;
  line-height: 1.25;
  text-align: left;
  cursor: pointer;
  color: #1f2937;
  overflow: hidden;
}

/* 课程名单行省略，地点单独一行，保证一眼能看见教室 */
.cell-title {
  display: block;
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
}

.cell-loc {
  display: block;
  margin-top: 1px;
  font-size: 10px;
  line-height: 1.2;
  color: #475569;
  overflow-wrap: anywhere;
}

.cell-loc.is-missing {
  color: #b45309;
}

.cell + .cell {
  margin-top: 3px;
}

.cell:hover {
  filter: brightness(0.97);
}

.cell.is-selected {
  outline: 2px solid #3b6cf6;
}

.cell-collapsed {
  border-color: #3b6cf6;
  background: #eef4ff;
  color: #3b6cf6;
  font-weight: 600;
  text-align: center;
}

.cell-count {
  display: block;
}

/* 折叠格里的地点：去重后列出，窄格里允许折行 */
.cell-locs {
  display: block;
  margin-top: 2px;
  font-size: 10px;
  font-weight: 400;
  line-height: 1.2;
  color: #475569;
  white-space: normal;
  overflow-wrap: anywhere;
}

.cell-stack {
  display: flex;
  flex-direction: column;
}

.tick {
  margin-right: 2px;
  font-weight: 700;
}

.empty {
  padding: 28px;
  color: #94a3b8;
}

.detail-mask {
  position: fixed;
  inset: 0;
  background: rgba(15, 23, 42, 0.42);
  display: flex;
  align-items: center;
  justify-content: center;
  z-index: 40;
}

.detail-card {
  width: min(520px, 92vw);
  max-height: 74vh;
  overflow: auto;
  background: #fff;
  border-radius: 14px;
  padding: 16px 18px;
  box-shadow: 0 18px 48px rgba(15, 23, 42, 0.24);
}

.detail-card header {
  display: flex;
  align-items: center;
  gap: 10px;
  margin-bottom: 10px;
}

.detail-card header .count {
  color: #64748b;
  font-size: 12px;
}

.detail-card header .btn {
  margin-left: auto;
}

.detail-card ul {
  list-style: none;
  margin: 0;
  padding: 0;
  display: flex;
  flex-direction: column;
  gap: 8px;
}

.detail-card li {
  display: flex;
  align-items: center;
  gap: 10px;
  border: 1px solid #eef1f7;
  border-radius: 10px;
  padding: 10px;
}

.detail-card .dot {
  width: 6px;
  align-self: stretch;
  border-radius: 3px;
}

.detail-card .body {
  flex: 1;
  min-width: 0;
}

.detail-card .title {
  font-weight: 600;
  font-size: 13px;
}

.detail-card .meta {
  color: #64748b;
  font-size: 12px;
  margin-top: 2px;
}
</style>
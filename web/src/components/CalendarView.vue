<script setup>
/**
 * FullCalendar 封装。
 *
 * - 三种视图：月（dayGridMonth）/ 周（timeGridWeek）/ 列表（listWeek），窄屏默认列表视图
 * - 拖拽移动、拉伸改变时长 → 通过 event-change 交给父组件调用 PATCH 接口
 * - 选中空白时间段 → select-range，用于快速新建
 * - datesSet → range-change，父组件据此按视野范围拉取数据
 */
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import FullCalendar from '@fullcalendar/vue3'
import dayGridPlugin from '@fullcalendar/daygrid'
import timeGridPlugin from '@fullcalendar/timegrid'
import interactionPlugin from '@fullcalendar/interaction'
import listPlugin from '@fullcalendar/list'
import zhCn from '@fullcalendar/core/locales/zh-cn'
import { TYPE_COLORS, typeColor } from '../utils/schedule'

const props = defineProps({
  events: { type: Array, default: () => [] },
  loading: { type: Boolean, default: false }
})

const emit = defineEmits(['event-click', 'select-range', 'event-change', 'range-change'])

const calendarRef = ref(null)
const isNarrow = ref(window.innerWidth < 900)

/** 父组件传进来的原始数据 → FullCalendar 事件对象 */
const calendarEvents = computed(() =>
  props.events.map((item) => ({
    id: String(item.id),
    title: item.title,
    start: item.start_time,
    end: item.end_time,
    allDay: false,
    backgroundColor: typeColor(item.type),
    borderColor: typeColor(item.type),
    extendedProps: { raw: item }
  }))
)

/** 日程卡片里要显示用户文本，必须转义，避免标题里的 < 破坏结构 */
function escapeHtml(raw) {
  return String(raw ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
}

/**
 * 自定义事件内容：地点直接印在卡片上，不用点开编辑框才看得到。
 * 月视图格子矮，地点跟在标题后面同一行；周/列表视图行高够，单独一行。
 */
function renderEventContent(arg) {
  const loc = (arg.event.extendedProps?.raw?.location || '').trim()
  const title = escapeHtml(arg.event.title)
  const time = escapeHtml(arg.timeText || '')
  if (arg.view.type === 'dayGridMonth') {
    const locPart = loc ? `<span class="fc-ev-loc"> · ${escapeHtml(loc)}</span>` : ''
    return {
      html: `<div class="fc-ev fc-ev-month"><span class="fc-ev-time">${time}</span> <span class="fc-ev-title">${title}</span>${locPart}</div>`
    }
  }
  const locLine = loc
    ? `<div class="fc-ev-loc">${escapeHtml(loc)}</div>`
    : '<div class="fc-ev-loc fc-ev-noloc">地点待确认</div>'
  return {
    html: `<div class="fc-ev"><div class="fc-ev-time">${time}</div><div class="fc-ev-title">${title}</div>${locLine}</div>`
  }
}

const headerToolbar = computed(() => ({
  left: 'prev,next today',
  center: 'title',
  right: isNarrow.value ? 'listWeek' : 'dayGridMonth,timeGridWeek,listWeek'
}))

const options = computed(() => ({
  plugins: [dayGridPlugin, timeGridPlugin, interactionPlugin, listPlugin],
  // 注意：@fullcalendar/vue3 只接收 options 一个 prop，
  // events 必须放在 options 里（单独的 :events 会被忽略）。
  events: calendarEvents.value,
  // 地点直接显示在卡片上，不依赖点开详情
  eventContent: renderEventContent,
  // 打开页面时按屏幕宽度决定默认视图
  initialView: isNarrow.value ? 'listWeek' : 'dayGridMonth',
  headerToolbar: headerToolbar.value,
  locale: zhCn,
  firstDay: 1, // 周一作为一周第一天
  buttonText: { today: '今天', month: '月', week: '周', list: '列表' },
  height: 'auto',
  expandRows: true,
  nowIndicator: true,
  selectable: true,
  selectMirror: true,
  editable: true,
  eventResizableFromStart: true,
  dayMaxEvents: 3,
  allDaySlot: false,
  slotMinTime: '06:30:00',
  slotMaxTime: '23:30:00',
  slotDuration: '00:30:00',
  slotLabelFormat: { hour: '2-digit', minute: '2-digit', hour12: false },
  eventTimeFormat: { hour: '2-digit', minute: '2-digit', hour12: false },
  noEventsText: '这段时间还没有日程',
  moreLinkText: (count) => `还有 ${count} 条`,
  eventClick: (info) => {
    info.jsEvent?.preventDefault()
    emit('event-click', info.event.extendedProps.raw)
  },
  select: (info) => {
    const start = info.startStr
    const end = info.endStr
    // 单纯点击某一天时，默认给一个 1 小时的时间块，体验更好
    emit('select-range', { start, end, allDay: info.allDay })
  },
  eventDrop: (info) => emit('event-change', { event: info.event, revert: info.revert }),
  eventResize: (info) => emit('event-change', { event: info.event, revert: info.revert }),
  datesSet: (info) => emit('range-change', { start: info.startStr, end: info.endStr })
}))

const getApi = () => calendarRef.value?.getApi?.()

/** 屏幕宽度跨过断点时自动切换视图 */
function handleResize() {
  const narrow = window.innerWidth < 900
  if (narrow === isNarrow.value) return
  isNarrow.value = narrow
  const api = getApi()
  if (!api) return
  const current = api.view.type
  if (narrow && current === 'dayGridMonth') api.changeView('listWeek')
  if (!narrow && current === 'listWeek') api.changeView('dayGridMonth')
}

onMounted(() => window.addEventListener('resize', handleResize))
onBeforeUnmount(() => window.removeEventListener('resize', handleResize))

/** 暴露给父组件：刷新尺寸、跳转到指定日期 */
defineExpose({
  getApi,
  gotoDate: (value) => getApi()?.gotoDate(value),
  refetch: () => calendarRef.value?.getApi()?.refetchEvents()
})

const legendTypes = Object.keys(TYPE_COLORS).map((key) => ({
  key,
  color: TYPE_COLORS[key],
  label: { course: '课程', homework: '作业', task: '任务', exam: '考试', activity: '活动', other: '其他' }[key]
}))
</script>

<template>
  <div class="calendar-panel">
    <div class="calendar-toolbar">
      <div class="legend">
        <span v-for="item in legendTypes" :key="item.key" class="legend-item">
          <i class="type-dot" :style="{ background: item.color }"></i>{{ item.label }}
        </span>
      </div>
      <div class="header-spacer"></div>
      <span v-if="loading" class="badge badge-muted">加载中…</span>
      <span v-else class="badge badge-muted">共 {{ events.length }} 条</span>
    </div>
    <FullCalendar ref="calendarRef" :options="options" />
  </div>
</template>
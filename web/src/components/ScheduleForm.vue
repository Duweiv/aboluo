<script setup>
/**
 * 日程编辑弹窗。
 *
 * 提交前会调用后端 /api/schedules/validate 做一次与入库完全一致的 JSON 校验，
 * 校验通过后再由父组件调用创建/更新接口 —— 这样前端也能复现后端规则。
 */
import { computed, reactive, ref, watch } from 'vue'
import { api } from '../api/client'
import {
  REMIND_OPTIONS,
  formatDateTime,
  fromLocalInput,
  toLocalInput,
  toSchedulePayload,
  typeColor,
  typeLabel
} from '../utils/schedule'

const props = defineProps({
  open: { type: Boolean, default: false },
  schedule: { type: Object, default: null },
  types: { type: Array, default: () => [] },
  defaultStart: { type: String, default: '' },
  defaultEnd: { type: String, default: '' },
  saving: { type: Boolean, default: false }
})

const emit = defineEmits(['close', 'submit', 'delete'])

const form = reactive({
  title: '',
  type: 'task',
  start: '',
  end: '',
  location: '',
  notes: '',
  remind_enabled: true,
  remind_minutes: 30
})

const errors = ref([])
const validating = ref(false)

/** 打开弹窗时初始化表单：编辑用原值，新建用当前选中的时间段 */
watch(
  () => [props.open, props.schedule],
  () => {
    if (!props.open) return
    errors.value = []
    if (props.schedule) {
      const item = props.schedule
      Object.assign(form, {
        title: item.title,
        type: item.type,
        start: toLocalInput(item.start_time),
        end: toLocalInput(item.end_time),
        location: item.location || '',
        notes: item.notes || '',
        remind_enabled: item.remind_enabled,
        remind_minutes: item.remind_minutes
      })
    } else {
      const start = props.defaultStart ? toLocalInput(props.defaultStart) : ''
      const end = props.defaultEnd ? toLocalInput(props.defaultEnd) : ''
      Object.assign(form, {
        title: '',
        type: 'task',
        start,
        end,
        location: '',
        notes: '',
        remind_enabled: true,
        remind_minutes: 30
      })
    }
  },
  { immediate: true }
)

/** 用户选中"课程"时，把默认提醒调成 15 分钟，符合课堂场景 */
watch(
  () => form.type,
  (value) => {
    if (props.schedule) return
    if (value === 'course') form.remind_minutes = 15
    else if (value === 'exam' || value === 'homework') form.remind_minutes = 1440
    else form.remind_minutes = 30
  }
)

const durationText = computed(() => {
  if (!form.start || !form.end) return ''
  const start = new Date(form.start)
  const end = new Date(form.end)
  const minutes = Math.round((end - start) / 60000)
  if (!Number.isFinite(minutes) || minutes <= 0) return ''
  if (minutes % 1440 === 0) return `${minutes / 1440} 天`
  if (minutes % 60 === 0) return `${minutes / 60} 小时`
  return `${minutes} 分钟`
})

const remindPreview = computed(() => {
  if (!form.remind_enabled || !form.start) return ''
  const start = new Date(form.start)
  if (Number.isNaN(start.getTime())) return ''
  const moment = new Date(start.getTime() - Number(form.remind_minutes) * 60000)
  return formatDateTime(moment)
})

function close() {
  emit('close')
}

async function submit() {
  errors.value = []
  const payload = toSchedulePayload({
    ...form,
    start_time: fromLocalInput(form.start),
    end_time: fromLocalInput(form.end),
    location: form.location || null,
    notes: form.notes || null,
    extracted_by: props.schedule?.extracted_by || 'manual'
  })

  // 先做一次本地快速校验，减少一次无谓请求
  if (!payload.title || !payload.title.trim()) {
    errors.value = ['请填写标题']
    return
  }
  if (!payload.start_time || !payload.end_time) {
    errors.value = ['请填写开始时间和结束时间']
    return
  }
  if (new Date(payload.end_time) <= new Date(payload.start_time)) {
    errors.value = ['结束时间必须晚于开始时间']
    return
  }

  try {
    validating.value = true
    const report = await api.validateSchedule(payload)
    if (!report.ok) {
      errors.value = report.errors.map(
        (err) => `${(err.loc || []).join('.') || '字段'}：${err.msg}`
      )
      return
    }
    emit('submit', toSchedulePayload(report.normalized || payload), props.schedule?.id)
  } catch (err) {
    errors.value = [err.message || '校验失败']
  } finally {
    validating.value = false
  }
}

function remove() {
  if (!props.schedule) return
  if (!window.confirm(`确定删除「${props.schedule.title}」吗？`)) return
  emit('delete', props.schedule.id)
}
</script>

<template>
  <div v-if="open" class="modal-mask" @click.self="close">
    <div class="modal" role="dialog" aria-modal="true" aria-labelledby="schedule-form-title">
      <div class="modal-head">
        <div id="schedule-form-title" class="modal-title">
          {{ schedule ? '编辑日程' : '新建日程' }}
        </div>
        <button class="btn btn-ghost btn-sm" @click="close" aria-label="关闭">✕</button>
      </div>

      <form class="modal-body" @submit.prevent="submit">
        <div class="field">
          <label class="label" for="sf-title">标题</label>
          <input
            id="sf-title"
            v-model="form.title"
            class="input"
            maxlength="200"
            placeholder="例如：高等数学 / 提交操作系统作业3"
            required
          />
        </div>

        <div class="field">
          <label class="label" for="sf-type">类型</label>
          <select id="sf-type" v-model="form.type" class="select">
            <option v-for="item in types" :key="item.value" :value="item.value">
              {{ item.label }}
            </option>
          </select>
          <span class="hint">
            <i class="type-dot" :style="{ background: typeColor(form.type), display: 'inline-block' }"></i>
            {{ typeLabel(form.type, types) }}
          </span>
        </div>

        <div class="field-row">
          <div class="field">
            <label class="label" for="sf-start">开始时间</label>
            <input id="sf-start" v-model="form.start" class="input" type="datetime-local" required />
          </div>
          <div class="field">
            <label class="label" for="sf-end">结束时间</label>
            <input id="sf-end" v-model="form.end" class="input" type="datetime-local" required />
          </div>
        </div>
        <div v-if="durationText" class="hint" style="margin-top: -6px; margin-bottom: 10px">
          时长 {{ durationText }}
        </div>

        <div class="field">
          <label class="label" for="sf-location">地点</label>
          <input id="sf-location" v-model="form.location" class="input" maxlength="200" placeholder="教学楼A301 / 线上" />
        </div>

        <div class="field">
          <label class="label" for="sf-notes">备注</label>
          <textarea
            id="sf-notes"
            v-model="form.notes"
            class="textarea"
            maxlength="2000"
            style="min-height: 80px"
            placeholder="任课教师、提交方式、需要携带的物品…"
          ></textarea>
        </div>

        <div class="field">
          <label class="switch">
            <input v-model="form.remind_enabled" type="checkbox" />
            <span>开启提醒</span>
          </label>
        </div>

        <div v-if="form.remind_enabled" class="field-row">
          <div class="field">
            <label class="label" for="sf-remind">提前提醒</label>
            <select id="sf-remind" v-model.number="form.remind_minutes" class="select">
              <option v-for="option in REMIND_OPTIONS" :key="option.value" :value="option.value">
                {{ option.label }}
              </option>
            </select>
          </div>
          <div class="field">
            <span class="label">提醒时间</span>
            <input class="input" :value="remindPreview" readonly />
          </div>
        </div>

        <div v-if="errors.length" class="alert alert-error" role="alert">
          <div v-for="(message, index) in errors" :key="index">{{ message }}</div>
        </div>
      </form>

      <div class="modal-foot">
        <button v-if="schedule" class="btn btn-danger btn-sm" type="button" @click="remove">删除</button>
        <div class="spacer"></div>
        <button class="btn" type="button" @click="close">取消</button>
        <button class="btn btn-primary" type="button" :disabled="saving || validating" @click="submit">
          <span v-if="saving || validating" class="spinner"></span>
          {{ schedule ? '保存修改' : '创建日程' }}
        </button>
      </div>
    </div>
  </div>
</template>
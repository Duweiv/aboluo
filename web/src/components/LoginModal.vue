<script setup>
/**
 * 管理员登录弹窗。
 *
 * 普通用户不需要登录就能用（数据归属由空间码决定）；这个入口只给管理员，
 * 登录成功后父组件会把界面切到管理面板。
 *
 * 只负责"输入账号密码 → 调接口 → 把结果交回父组件"，不碰全局状态。
 * 后端把"用户不存在 / 密码错 / 账号被禁用"统一成同一句 401 文案，
 * 所以这里原样展示后端 detail 即可，前端不再自作聪明地区分原因。
 */
import { ref, watch } from 'vue'

const props = defineProps({
  open: { type: Boolean, default: false },
  /** 过期或被踢下线时传进来的提示，例如「登录已过期」 */
  notice: { type: String, default: '' },
  /** 真正的登录动作（返回 Promise）；抛错时消息会显示在表单里 */
  submitHandler: { type: Function, required: true },
})

const emit = defineEmits(['close', 'success'])

const username = ref('')
const password = ref('')
const error = ref('')
const submitting = ref(false)

watch(
  () => props.open,
  (open) => {
    if (open) {
      error.value = props.notice || ''
      password.value = ''
    }
  },
)

async function onSubmit() {
  error.value = ''
  if (!username.value.trim() || !password.value) {
    error.value = '请填写用户名和密码'
    return
  }
  submitting.value = true
  try {
    await props.submitHandler({ username: username.value.trim(), password: password.value })
    password.value = ''
    emit('success')
  } catch (err) {
    error.value = err?.message || '登录失败'
  } finally {
    submitting.value = false
  }
}
</script>

<template>
  <div v-if="open" class="modal-mask" @click.self="emit('close')">
    <div class="modal-card login-card">
      <h3>管理员登录</h3>
      <p class="modal-hint">
        只有管理员账号能进入管理界面。普通用户不需要登录——直接用日历、课表、粘贴识别即可。
      </p>

      <label class="field">
        <span>用户名</span>
        <input v-model="username" autocomplete="username" spellcheck="false" @keyup.enter="onSubmit" />
      </label>
      <label class="field">
        <span>密码</span>
        <input
          v-model="password"
          type="password"
          autocomplete="current-password"
          @keyup.enter="onSubmit"
        />
      </label>

      <p v-if="error" class="field-error">{{ error }}</p>

      <div class="modal-actions">
        <button class="btn btn-sm" type="button" @click="emit('close')">取消</button>
        <span class="modal-spacer"></span>
        <button class="btn btn-primary btn-sm" type="button" :disabled="submitting" @click="onSubmit">
          {{ submitting ? '登录中…' : '进入管理' }}
        </button>
      </div>
    </div>
  </div>
</template>

<style scoped>
.login-card {
  max-width: 380px;
}

.login-card .field {
  display: flex;
  flex-direction: column;
  gap: 6px;
  margin-bottom: 12px;
}

.login-card .field input {
  padding: 8px 10px;
  border: 1px solid #d7deea;
  border-radius: 8px;
  font-size: 14px;
}

.login-card .field-error {
  margin: 0 0 4px;
  color: #c0392b;
  font-size: 13px;
}
</style>
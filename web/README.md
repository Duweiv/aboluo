# 网页端（Vue 3 + Vite + FullCalendar）

与后端同一套接口的响应式日历界面：粘贴文本/上传文件提取、日历查看、拖拽改时间、提醒设置、ICS 导出。

## 1. 运行

```bash
cd web
npm install          # 首次安装依赖
npm run dev          # 开发模式，默认 http://localhost:5173
```

`vite.config.js` 已把 `/api` 反向代理到 `http://127.0.0.1:8000`，所以开发时**只需**启动后端 + 前端两个进程，不存在跨域问题。

生产构建：

```bash
npm run build        # 产物在 web/dist
npm run preview      # 本地预览构建结果
```

> 构建完成后重新启动后端，`http://127.0.0.1:8000/` 会直接托管 `web/dist`，
> 此时只需要一个进程（FastAPI）即可同时提供接口与页面。

## 2. 页面结构

| 区域 | 说明 |
| --- | --- |
| 顶栏 | 引擎状态（AI/规则）、开启浏览器提醒、导出 ICS、新建日程 |
| 左侧「提取日程」 | 粘贴文本 / 上传文件（txt、docx、可复制 pdf）→ 提取预览 → 勾选保存 |
| 左侧提示卡 | 交互说明（点击编辑、拖拽改时间、空白处拖选新建） |
| 右侧日历 | FullCalendar：月 / 周 / 列表三视图，窄屏自动切列表视图 |

## 3. 交互细节

- **提取预览**：结果先以卡片列表展示，可勾选/移除，确认后调用 `POST /api/schedules/bulk` 入库，避免模型猜测污染日历。
- **编辑**：点击事件打开弹窗，保存前调用 `POST /api/schedules/validate`，与后端入库规则完全一致。
- **拖拽**：`eventDrop` / `eventResize` 触发 `PATCH /api/schedules/{id}`，失败自动回滚视觉位置。
- **提醒**：浏览器通知（`Notification` API）。页面每 30 秒扫描一次到点提醒，`remind_at` 已过的只弹一次；关闭页面则不会提醒（这是 Web 的固有限制，App 端用系统通知解决）。
- **导出**：`GET /api/schedules/export.ics` 拿到 Blob 后触发下载，文件名形如 `我的日程-20261206.ics`。

## 4. 目录

```
web/
├── index.html
├── vite.config.js       # /api 代理、构建配置
├── package.json
└── src/
    ├── main.js          # createApp + 全局样式
    ├── App.vue          # 数据加载、CRUD、提醒轮询、ICS 导出
    ├── styles.css       # 设计系统（变量、组件、响应式、FullCalendar 覆盖）
    ├── api/client.js    # fetch 封装 + 错误归一化
    ├── utils/schedule.js# 载荷清洗、时间格式化、类型颜色
    └── components/
        ├── CalendarView.vue    # FullCalendar 封装
        ├── ExtractPanel.vue    # 文本/文件提取面板
        └── ScheduleForm.vue    # 新建/编辑弹窗
```

## 5. 注意事项

- `@fullcalendar/vue3` **只接收一个 `options` prop**：`events` 必须放进 `options` 里，写成 `:events="..."` 会被静默忽略（本项目踩过这个坑，已在组件注释中标注）。
- 后端 `ScheduleCreate` 禁止额外字段，提交前必须剔除 `duration_minutes`/`type_label`/`remind_at` 等计算字段，`utils/schedule.js#toSchedulePayload` 负责这件事。
- 时间统一按"本地朴素时间"处理：`datetime-local` 输入 + 后端返回的 `YYYY-MM-DDTHH:MM:SS`，不做时区换算，避免"存进去少 8 小时"。
- 日历查询参数带时区（FullCalendar 默认给 `+08:00`），后端会先归一化成朴素时间再比较。若自行改后端，注意别丢掉这一步。
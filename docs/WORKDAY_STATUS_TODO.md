# Статус рабочего дня: TODO

## Актуальный статус · 2026-11-26

Кодовая часть закрыта: выделены `WorkdayRepository`/`WorkdayRepositoryImpl`,
feature flag/status/day types загружаются и кешируются независимо, очередь
имеет retry/backoff, parking постоянных 4xx и после четырёх попыток, а parked
событие не блокирует FIFO. Ошибка сохраняет HTTP-код и серверное сообщение.
Интеграционные тесты подтверждают auth retry 401/403, 409 reconciliation и
парковку 422, если статус сервера не показывает успешное применение.
Проверки: `test/features/workday/`,
`test/core/services/workday_retry_policy_test.dart`,
`test/core/services/pending_workday_sync_service_test.dart`, полный Flutter
suite 243/243 и `flutter analyze --no-pub` без ошибок.

Открыты только dev/device сценарии: partial refresh при реальных отказах,
координаты и start/end, 401/403, 409/422/reconciliation, холодный запуск и
resume. 26.11 iPhone 16 Simulator (iOS 26.5) был авторизован, но workday
экран/действия не проверялись; по просьбе пользователя simulator сейчас
остановлен и стёрт, финальный smoke потребует повторного входа. Android UI
smoke исключён по просьбе пользователя.

Дата сверки: 2026-08-17
Источник требований: `TZ_workday_status_mobile.md`
Проверено на: `https://dev.lima.uz/api`

## Подтвержденный API-контракт

- [x] `GET /api/Global` содержит флаг `feature.workday.checkin.checkout`.
- [x] Значения конфигурации приходят строками (`"true"` / `"false"`), а не JSON boolean.
- [x] `GET /api/WorkDay/status` существует.
- [x] `GET /api/DayType` существует.
- [x] `POST /api/WorkDay/start` принимает `day_type_id`, `latitude`, `longitude`.
- [x] `POST /api/WorkDay/end` принимает `latitude`, `longitude`.
- [ ] Backend должен описать response schemas для status/start/end в Swagger: сейчас там только `200 Success` без модели.

Фактический ответ `GET /api/WorkDay/status`:

```json
{
  "is_started": false,
  "is_completed": false,
  "start_time": null,
  "end_time": null,
  "day_type_id": null,
  "day_type_name": null,
  "is_late": false,
  "duration": null
}
```

Фактические типы рабочего дня:

1. `Обычный день` — `Визиты к врачам и в аптеки`.
2. `Больничный` — `Не планируются визиты`.
3. `Работа в офисе` — `Административная работа`.

## Data и domain

- [ ] Добавить typed `WorkdayRepository`, не передавать raw `Map` в presentation.
- [x] Добавить immutable `WorkdayStatus` с полями `isStarted`, `isCompleted`, `startTime`, `endTime`, `dayTypeId`, `dayTypeName`, `isLate`, `duration`.
- [x] Добавить typed `DayType` с `id`, `name`, `description` (`desc` в API).
- [x] Исправить текущий парсер: API не возвращает строковое поле `status` со значениями `started/ended`.
- [x] Сохранять последний успешный статус и справочник типов локально для offline-first отображения.
- [x] Добавить typed parsing строковых feature flags.
- [x] Обновлять статус при preload на splash и при возврате приложения из background.

## ViewModel

- [x] Сделать единый immutable UI-state: initial/loading/content/actionLoading/error.
- [x] Разделить загрузку экрана и выполнение start/end, чтобы карточка не исчезала при ошибке действия.
- [x] При открытии главной параллельно получить feature flag, статус и типы дня.
- [x] Перед start/end запросить геопозицию с таймаутом 5 секунд.
- [x] При отказе/таймауте отправлять согласованный fallback (`0,0` по текущему ТЗ).
- [x] После успешного start/end сразу перечитать status и сохранить подтвержденный локальный снимок.
- [x] Не показывать success до подтвержденного 2xx.

## UI

- [x] Встроить карточку рабочего дня в главную страницу по макету.
- [x] Скрывать весь блок, если `feature.workday.checkin.checkout != true`.
- [x] Состояние «не начат»: статус, выбор типа, CTA открытия bottom sheet.
- [x] Bottom sheet выбора типа: название, описание, выбранное состояние, кнопка подтверждения.
- [x] Состояние «активен»: зеленый индикатор, название типа, время начала, красная кнопка «Завершить».
- [x] Состояние «завершен»: read-only карточка до смены статуса на сервере.
- [x] Добавить loading/disabled состояния кнопок без изменения размеров карточки.
- [x] Добавить haptic/press-анимации по существующим компонентам проекта.
- [x] Добавить локализацию ru/en/uz-Latn/uz-Cyrl для статичных подписей.

## Открытые вопросы и расхождения

- [ ] В ТЗ перечислены 5 типов дня, но dev API и Swagger допускают только IDs 1–3; использовать фактический справочник или расширять backend?
- [ ] `Accept-Language` сейчас не локализует `DayType`: для всех четырех языков API вернул русский текст. Нужна локализация backend либо стабильный code для клиентского словаря.
- [ ] Уточнить UX завершенного дня: карточка остается до смены календарной даты, исчезает или становится read-only?
- [ ] Уточнить timezone для определения нового рабочего дня и формат `start_time/end_time`.
- [ ] Уточнить, разрешено ли начать день офлайн. Без серверного idempotency безопаснее показывать локальный статус, но start/end ставить в pending только после отдельного решения.
- [ ] На тестовом аккаунте флаг сейчас `false`; для приемки backend должен включить его на dev.

## Готовность

- [ ] Прогнать ручную проверку трёх состояний после холодного старта и resume (dev-флаг пока выключен).
- [ ] Проверить start/end с геолокацией, отказом, таймаутом и серверной ошибкой на dev.
- [x] Локальное состояние меняется только после успешного ответа start/end; затем статус перечитывается с сервера.
- [ ] Проверить offline-отображение последнего кэша без бесконечного loader.
- [x] Тексты добавлены во все четыре локали.

## Аудит реализации 2026-08-20

Этот раздел отражает фактический код и имеет приоритет над более ранними
галочками и открытыми вопросами выше.

### Реализовано

- [x] Feature flag, status и day types загружаются, типизированно парсятся и
  кешируются отдельно для пользователя.
- [x] Start/end используют геопозицию с fallback `0,0`, поддерживают online и
  optimistic offline-сценарий с FIFO-очередью.
- [x] Есть локальная защита от повторного offline-start после уже завершённого
  дня; online-сценарий показывает текст ошибки API.
- [x] Карточка активного дня, bottom sheet выбора типа, disabled/action loading,
  локализации и обработка ошибок реализованы.
- [x] После завершения UI намеренно возвращается к той же карточке, что и до
  старта. Отдельная read-only карточка завершённого дня больше не является
  продуктовым требованием.
- [x] Время API корректируется динамическим `DateTime.now().timeZoneOffset`, а
  не жёстким `-5`. Это временная совместимость с backend, который сохраняет
  локальное время со сдвигом, но возвращает строку без timezone.

### Реализовано частично

- [~] Feature flag, status и day types запускаются параллельно, но объединены
  одним `Future.wait`: ошибка одного запроса отменяет применение успешных
  результатов двух остальных.
- [~] Очередь start/end сохраняет попытки и последнюю ошибку, но не различает
  transient и permanent failure и не имеет parked/dead-letter состояния.
- [~] `WorkdayNotifier` использует immutable state, однако сам напрямую
  оркестрирует `RemoteApiService`, `LocalDatabase` и `SharedPreferences`.

### Не реализовано

- [ ] Domain-контракт `WorkdayRepository` и data-реализация, скрывающая API,
  cache и pending queue от presentation/provider слоя.
- [ ] Независимое обновление feature flag, status и day types с частичным
  применением успешных ответов.
- [ ] Парковка неисправимых workday-событий после постоянной 4xx или лимита
  попыток, включая диагностируемую причину и отсутствие бесконечного retry.
- [ ] Тесты reconciliation, permanent/transient retry, resume и частично
  успешного refresh.

Фактический справочник содержит три типа рабочего дня. До изменения backend
клиент должен отображать ответ `/DayType`, а не ожидать пять фиксированных
пунктов.

Детальный порядок исправлений, критерии приёмки и команды проверки находятся в
[`CURRENT_IMPLEMENTATION_GAPS_TODO.md`](CURRENT_IMPLEMENTATION_GAPS_TODO.md).

## Аудит реализации 2026-08-21

### Закрыто в коде

- [x] Выделены `WorkdayRepository` и `WorkdayRepositoryImpl`; provider больше не
  обращается напрямую к API, SQLite, prefs и location service.
- [x] Feature flag, status и day types загружаются отдельными методами и
  применяются независимо: сбой одного endpoint не стирает успешные секции.
  Кеш типизированный и привязан к пользователю.
- [x] Workday queue использует additive-поля `status`, `next_retry_at`,
  `parked_at`, `http_status`. Validation 4xx паркуется сразу, transient ошибки
  получают backoff, после четырёх попыток запись паркуется и не блокирует FIFO.
  Reconciliation для 409/422 сохраняет idempotent resume.
- [x] Добавлен `WorkdayRetryPolicy` и тесты permanent/transient/limit/backoff;
  `flutter analyze --no-pub` без ошибок, полный `flutter test` проходит.

### Осталось проверить вручную на dev API

- [ ] Проверить холодный старт, partial refresh при отказе каждого из трёх
  endpoint и отображение кеша после resume.
- [ ] Проверить start/end с реальными координатами, 401/403, 409/422, 4xx,
  timeout и восстановление после parked записи.

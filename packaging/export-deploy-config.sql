-- 导出本机"配置"为一份 JSON 快照，供分发时首次启动导入。
--
-- 刻意排除的东西（带上会出问题）：
--   auth.*                    密码哈希与 refresh token
--   *_v[0-9] / *_seed_v1      迁移标记。带过去会让新库以为迁移已跑过，
--                             反而导致拦截规则 / 工具绑定 / agent seed 全部缺失。
--   python_interpreter        本机绝对路径，由程序启动时自动探测
--   global_proxy / web_search_proxy   可能含代理口令
--   llm_judge_profile_id      指向本机 llm_profiles.id
--   llm_profiles / credentials / mcp 密钥   凭据
--   tools                     builtin 由 schema seed、shell 行由 autobind 生成，无需带

-- 调用方式（不要用 -f 配合 \pset，提示语会混进 JSON）：
--   psql -h .. -p .. -U .. -d .. -t -A -q -f export-deploy-config.sql > deploy-config.json

WITH
-- ① settings 白名单：只带"纯配置"语义的 key
keep_settings AS (
  SELECT key, value FROM settings
  WHERE key LIKE 'armor%'                            -- armor_enabled / armor_prompt / armor.agent.*
     AND key <> 'armor_preset_active'                   -- 该值是新库里的预设 id，导出时按「名字」重映射（见 armor.active_preset），
                                                       -- 直接带旧 id 会覆盖导入逻辑按名字算出的新 id
     OR key IN (
          'guard_auto_allow',
          'intercept_enabled_tools',
          'asset_intercept_default_rules_v1',        -- 注意：这是"资产拦截默认规则内容"，不是迁移标记
          'task_concurrency_enabled',
          'task_concurrency_limit',
          'workers',
          'traffic_capture',
          'notify_enabled',
          'web_search_enabled',
          'web_search_backend',
          'roe_enforcement',
          'noa_compaction',
          'agent_traffic_binding',
          'llm_judge_enabled',
          'llm_judge_prompt',
          'llm_judge_timeout_seconds',
          'llm_judge_fail_action',
          'llm_judge_ask_timeout_seconds',
          'llm_judge_ask_timeout_action'
        )
),
-- ② 破甲预设：全带
armor_presets_json AS (
  SELECT coalesce(json_agg(json_build_object('name', name, 'text', text) ORDER BY id), '[]'::json) AS j
  FROM armor_presets
),
-- ③ 当前激活预设的 name（新库里 id 会变，只能用 name 重新定位）
active_preset AS (
  SELECT coalesce(
           (SELECT name FROM armor_presets WHERE id::text = (SELECT value FROM settings WHERE key='armor_preset_active')),
           ''
         ) AS name
),
-- ④ 拦截规则：全带（不带 id / 时间戳）
rules_json AS (
  SELECT coalesce(json_agg(json_build_object(
           'name', name,
           'enabled', enabled,
           'priority', priority,
           'match_target', match_target,
           'match_type', match_type,
           'pattern', pattern,
           'action', action,
           'message', message,
           'timeout_enabled', timeout_enabled,
           'timeout_seconds', timeout_seconds,
           'timeout_action', timeout_action,
           'builtin', builtin
         ) ORDER BY priority, id), '[]'::json) AS j
  FROM intercept_rules
),
-- ⑤ 资产拦截规则（若有）
asset_rules_json AS (
  SELECT coalesce(json_agg(to_jsonb(t) - 'id' - 'created_at' - 'updated_at'), '[]'::json) AS j
  FROM asset_intercept_rules t
),
-- ⑥ 每个 agent 的**当前**提示词（不是历史版本）
prompts_json AS (
  SELECT coalesce(json_object_agg(a.key, p.template_text), '{}'::json) AS j
  FROM agents a
  JOIN agent_prompts p ON p.id = a.current_prompt_id
),
-- ⑦ agent 配置字段（不带 llm_profile_id —— 那是本机 profile 的外键）
agents_json AS (
  SELECT coalesce(json_object_agg(a.key, json_build_object(
           'enabled', a.enabled,
           'max_turns', a.max_turns,
           'run_seconds', a.run_seconds,
           'web_search', a.web_search,
           'interactive_shell', a.interactive_shell,
           'trigger_run_mode', a.trigger_run_mode,
           'trigger_merge_mode', a.trigger_merge_mode,
           'trigger_max_parallel', a.trigger_max_parallel
         )), '{}'::json) AS j
  FROM agents a
),
-- ⑧ 任务模板
templates_json AS (
  SELECT coalesce(json_agg(to_jsonb(t) - 'id' - 'created_at' - 'updated_at'), '[]'::json) AS j
  FROM task_templates t
)
SELECT json_build_object(
  'schema_version', 1,
  'armor', json_build_object(
    'enabled',       coalesce((SELECT value FROM settings WHERE key='armor_enabled'), 'true'),
    'active_preset', (SELECT name FROM active_preset),
    'presets',       (SELECT j FROM armor_presets_json),
    'agent_switches',(SELECT coalesce(json_object_agg(
                        regexp_replace(key, '^armor\.agent\.', ''), value), '{}'::json)
                      FROM settings WHERE key LIKE 'armor.agent.%')
  ),
  'settings',       (SELECT coalesce(json_object_agg(key, value), '{}'::json) FROM keep_settings),
  'intercept_rules',(SELECT j FROM rules_json),
  'asset_intercept_rules', (SELECT j FROM asset_rules_json),
  'agent_prompts',  (SELECT j FROM prompts_json),
  'agents',         (SELECT j FROM agents_json),
  'task_templates', (SELECT j FROM templates_json)
)::text;

-- agendador.lua (build estável p/ OBS 28+ sem properties_clear)
-- • Até 10 slots fixos (ative os que usar)
-- • Dropdowns de Cenas e Fonte de Texto
-- • Tolerância (catch-up), RTMP, Start/Stop, Contador assíncrono
-- • Teste 10s, Exportar/Importar JSON

local obs = obslua

------------------------------------------------------------
-- JSON (cjson se houver; senão fallback simples)
------------------------------------------------------------
local json = nil
local has_cjson, cjson = pcall(require, "cjson")
if has_cjson then json = cjson end

local function log(...) obs.script_log(obs.LOG_INFO, "[agendador.lua] "..table.concat({...}," ")) end
if not has_cjson then log("cjson NÃO encontrado; usando JSON simples") end

local function json_encode(tbl)
  if json then return json.encode(tbl) end
  local function esc(s) return (tostring(s):gsub("\\","\\\\"):gsub('"','\\"'):gsub("\n","\\n")) end
  local first = true
  local out = {"{"}
  for k,v in pairs(tbl) do
    if not first then table.insert(out, ",") end
    first = false
    local t = type(v); local val = "null"
    if     t=="string"  then val = '"'..esc(v)..'"'
    elseif t=="number"  then val = tostring(v)
    elseif t=="boolean" then val = v and "true" or "false"
    elseif t=="table"   then val = json_encode(v) end
    table.insert(out, '"'..esc(k)..'":'..val)
  end
  table.insert(out, "}")
  return table.concat(out)
end

local function json_decode(s)
  if json then return json.decode(s) end
  local ok, res = pcall(function()
    local src = s:gsub('"%s*:%s*','"='):gsub('null','nil')
    return load("return "..src)()
  end)
  if ok then return res end
  return nil
end

------------------------------------------------------------
-- Estado
------------------------------------------------------------
local MAX_SLOTS = 10

local SETTINGS = {
  enabled       = true,
  grace_min     = 3,
  selected_slot = 1,
  export_path   = "",
  import_path   = "",
  slots_json    = "{}", -- guardo espelho dos 10 slots
}

-- modelo de slot
local function default_slot(i)
  return {
    active = (i==1), name = "Slot "..i,
    start = "08:59", ["end"] = "10:30",
    cdScene = "", cdTextSrc = "", cdSeconds = 10,
    liveScene = "", transitionMs = 300,
    closingScene = "FIM", delayBeforeStopSec = 10,
    rtmpUrl = "", streamKey = "", authUser = "", authPass = ""
  }
end

local slots = {}        -- 1..MAX_SLOTS
local fired_today = {}  -- por índice: { _fired=false, _stopFired=false }
local last_daykey = ""

-- estados assíncronos
local cd_state   = nil  -- {left, textsrc, after_scene, trans_ms}
local stop_state = nil  -- {left}

------------------------------------------------------------
-- Helpers
------------------------------------------------------------
local function pad2(n) n = tonumber(n) or 0; return string.format("%02d", n) end
local function format_countdown(sec)
  if sec < 0 then sec = 0 end
  local h = math.floor(sec/3600); sec = sec % 3600
  local m = math.floor(sec/60); local s = sec%60
  if h>0 then return string.format("%s:%s:%s", pad2(h), pad2(m), pad2(s)) end
  return string.format("%s:%s", pad2(m), pad2(s))
end
local function today_key()
  local t = os.date("*t")
  return string.format("%04d-%02d-%02d", t.year, t.month, t.day)
end
local function seconds_of_day(now)
  local t = os.date("*t", now or os.time())
  return t.hour*3600 + t.min*60 + t.sec
end

-- >>> ÚNICA CORREÇÃO: trata segundos ausentes corretamente <<<
local function parse_hms(s)
  if not s or s=="" then return nil end
  local h, m, se_str = s:match("^(%d%d?):(%d%d):?(%d?%d?)$")
  if not h or not m then return nil end
  local se
  if se_str == nil or se_str == "" then
    se = 0
  else
    se = tonumber(se_str)
    if not se then return nil end
  end
  h, m = tonumber(h), tonumber(m)
  if h<0 or h>23 or m<0 or m>59 or se<0 or se>59 then return nil end
  return {h=h, mi=m, se=se}
end
-- <<< FIM DA CORREÇÃO >>>

------------------------------------------------------------
-- OBS helpers (cenas e fontes)
------------------------------------------------------------
local function list_scenes()
  local names = {}
  local scenes = obs.obs_frontend_get_scenes()
  if scenes ~= nil then
    for _, scn in ipairs(scenes) do
      table.insert(names, obs.obs_source_get_name(scn))
    end
    for _, s in ipairs(scenes) do obs.obs_source_release(s) end
  end
  table.sort(names, function(a,b) return tostring(a):lower()<tostring(b):lower() end)
  return names
end

local function list_text_sources()
  local names = {}
  local sources = obs.obs_enum_sources()
  if sources ~= nil then
    for _, src in ipairs(sources) do
      local kind = obs.obs_source_get_unversioned_id(src)
      if kind=="text_gdiplus" or kind=="text_ft2_source" or kind=="text_gdiplus_v2" or kind=="text_ft2_source_v2" then
        table.insert(names, obs.obs_source_get_name(src))
      end
    end
    obs.source_list_release(sources)
  end
  table.sort(names, function(a,b) return tostring(a):lower()<tostring(b):lower() end)
  return names
end

local function set_text(source_name, text)
  if not source_name or source_name=="" then return end
  local src = obs.obs_get_source_by_name(source_name)
  if not src then
    log("Fonte de texto não encontrada:", source_name)
    return
  end
  local s = obs.obs_data_create()
  obs.obs_data_set_string(s, "text", tostring(text or ""))
  obs.obs_source_update(src, s)
  obs.obs_data_release(s)
  obs.obs_source_release(src)
end

local function find_scene_by_name(name)
  if not name or name=="" then return nil end
  local scenes = obs.obs_frontend_get_scenes()
  if scenes ~= nil then
    for _, scn in ipairs(scenes) do
      if obs.obs_source_get_name(scn) == name then
        for _, s in ipairs(scenes) do
          if s ~= scn then obs.obs_source_release(s) end
        end
        return scn
      end
    end
    for _, s in ipairs(scenes) do obs.obs_source_release(s) end
  end
  return nil
end

local function safe_switch(scene_name, trans_ms)
  if not scene_name or scene_name=="" then return end
  if trans_ms and trans_ms >= 0 then
    obs.obs_frontend_set_transition_duration(tonumber(trans_ms) or 300)
  end
  local src = find_scene_by_name(scene_name)
  if src then
    obs.obs_frontend_set_current_scene(src)
    obs.obs_source_release(src)
  else
    log("[switch] cena não encontrada:", scene_name)
  end
end

------------------------------------------------------------
-- Streaming helpers
------------------------------------------------------------
local function streaming_active() return obs.obs_frontend_streaming_active() end
local function start_stream()
  if not streaming_active() then obs.obs_frontend_streaming_start() end
end
local function stop_stream()
  if streaming_active() then obs.obs_frontend_streaming_stop() end
end

local function apply_rtmp_service(url, key, user, pass)
  if not url or url=="" or not key or key=="" then return end
  if streaming_active() then
    log("Transmissão ativa — não alterei o serviço RTMP agora (evitando erro).")
    return
  end
  local svc = obs.obs_service_create("rtmp_custom", "custom", nil, nil)
  local data = obs.obs_data_create()
  obs.obs_data_set_string(data, "server", url)
  obs.obs_data_set_string(data, "key", key)
  if user and user~="" then obs.obs_data_set_string(data, "username", user) end
  if pass and pass~="" then obs.obs_data_set_string(data, "password", pass) end
  if (user and user~="") or (pass and pass~="") then
    obs.obs_data_set_bool(data, "use_auth", true)
  end
  obs.obs_service_update(svc, data)
  obs.obs_frontend_set_streaming_service(svc)
  obs.obs_data_release(data)
  obs.obs_service_release(svc)
end

------------------------------------------------------------
-- Persistência (carregar/salvar)
------------------------------------------------------------
local function ensure_fired_table()
  for i=1,MAX_SLOTS do
    if not fired_today[i] then fired_today[i] = { _fired=false, _stopFired=false } end
  end
end

local function load_slots_from_settings()
  slots = {}
  local obj = json_decode(SETTINGS.slots_json or "{}")
  if type(obj) ~= "table" then obj = {} end
  for i=1,MAX_SLOTS do
    local it = obj[tostring(i)]
    if type(it)~="table" then it = default_slot(i) end
    slots[i] = {
      active = (it.active ~= false),
      name = it.name or ("Slot "..i),
      start = it.start or "",
      ["end"] = it["end"] or "",
      cdScene = it.cdScene or "",
      cdTextSrc = it.cdTextSrc or "",
      cdSeconds = tonumber(it.cdSeconds or 10) or 10,
      liveScene = it.liveScene or "",
      transitionMs = tonumber(it.transitionMs or 300) or 300,
      closingScene = it.closingScene or "",
      delayBeforeStopSec = tonumber(it.delayBeforeStopSec or 5) or 5,
      rtmpUrl = it.rtmpUrl or "",
      streamKey = it.streamKey or "",
      authUser = it.authUser or "",
      authPass = it.authPass or "",
    }
  end
  local key = today_key()
  if last_daykey ~= key then
    fired_today = {}
    ensure_fired_table()
    last_daykey = key
  else
    ensure_fired_table()
  end
end

local function save_slots_to_settings()
  local out = {}
  for i=1,MAX_SLOTS do out[tostring(i)] = slots[i] end
  SETTINGS.slots_json = json_encode(out)
end

------------------------------------------------------------
-- Countdown / Stop (assíncronos)
------------------------------------------------------------
local function cd_tick()
  if not cd_state then obs.timer_remove(cd_tick); return end
  cd_state.left = (cd_state.left or 0) - 1
  if cd_state.left <= 0 then
    if cd_state.textsrc and cd_state.textsrc~="" then set_text(cd_state.textsrc, "") end
    obs.timer_remove(cd_tick)
    local after_scene, trans = cd_state.after_scene, cd_state.trans_ms
    cd_state = nil
    if after_scene and after_scene~="" then safe_switch(after_scene, trans) end
    return
  end
  if cd_state.textsrc and cd_state.textsrc~="" then
    set_text(cd_state.textsrc, format_countdown(cd_state.left))
  end
end

local function start_countdown(sec, textsrc, after_scene, trans_ms)
  sec = tonumber(sec or 0) or 0
  if sec <= 0 then
    if after_scene and after_scene~="" then safe_switch(after_scene, trans_ms) end
    return
  end
  cd_state = { left=sec, textsrc=textsrc, after_scene=after_scene, trans_ms=trans_ms }
  if textsrc and textsrc~="" then set_text(textsrc, format_countdown(sec)) end
  obs.timer_remove(cd_tick); obs.timer_add(cd_tick, 1000)
end

local function stop_tick()
  if not stop_state then obs.timer_remove(stop_tick); return end
  stop_state.left = (stop_state.left or 0) - 1
  if stop_state.left <= 0 then
    obs.timer_remove(stop_tick)
    stop_state = nil
    stop_stream()
  end
end

local function schedule_stop(delay_sec)
  delay_sec = tonumber(delay_sec or 0) or 0
  if delay_sec <= 0 then stop_stream(); return end
  stop_state = { left = delay_sec }
  obs.timer_remove(stop_tick); obs.timer_add(stop_tick, 1000)
end

------------------------------------------------------------
-- Execução de slots
------------------------------------------------------------
local function run_start_for(i)
  local s = slots[i]; if not s or s.active==false then return end
  if (not s.rtmpUrl or s.rtmpUrl=="") or (not s.streamKey or s.streamKey=="") then
    log("Slot",i, s.name or "", "sem URL/Chave — ignorado.")
    return
  end
  log("▶️ Iniciando slot #"..i..": "..(s.name or "(sem nome)"))

  apply_rtmp_service(s.rtmpUrl, s.streamKey, s.authUser, s.authPass)
  if s.cdScene and s.cdScene~="" then safe_switch(s.cdScene, nil) end
  start_stream()

  local cd = math.max(0, tonumber(s.cdSeconds or 0) or 0)
  if cd>0 and s.cdTextSrc and s.cdTextSrc~="" then
    start_countdown(cd, s.cdTextSrc, s.liveScene, tonumber(s.transitionMs or 300) or 300)
  else
    if s.liveScene and s.liveScene~="" then
      safe_switch(s.liveScene, tonumber(s.transitionMs or 300) or 300)
    end
  end

  fired_today[i]._fired = true
end

local function run_stop_for(i)
  local s = slots[i]; if not s or s.active==false then return end
  log("⏹ Encerrando slot #"..i..": "..(s.name or "(sem nome)"))
  if s.closingScene and s.closingScene~="" then safe_switch(s.closingScene, nil) end
  local delay = math.max(0, tonumber(s.delayBeforeStopSec or 0) or 0)
  if delay>0 then log("Aguardando "..delay.."s antes de encerrar a transmissão…") end
  schedule_stop(delay)
  fired_today[i]._stopFired = true
end

------------------------------------------------------------
-- Agendador (tick 1s)
------------------------------------------------------------
local function scheduler_tick()
  if not SETTINGS.enabled then return end

  local key = today_key()
  if last_daykey ~= key then
    fired_today = {}
    ensure_fired_table()
    last_daykey = key
  end

  local now = os.time()
  local sod = seconds_of_day(now)
  local grace = (tonumber(SETTINGS.grace_min or 0) or 0) * 60

  for i=1,MAX_SLOTS do
    local slot = slots[i]
    if slot and slot.active ~= false then
      local st = parse_hms(slot.start)
      local en = parse_hms(slot["end"])

      if fired_today[i] and not fired_today[i]._fired and st then
        local startSod = st.h*3600 + st.mi*60 + st.se
        local stopSod  = en and (en.h*3600 + en.mi*60 + en.se) or nil
        local inWindow  = (sod == startSod) or (sod > startSod and (sod - startSod) <= grace)
        local beforeEnd = (stopSod == nil) or (sod < stopSod)
        if inWindow and beforeEnd then
          log(string.format("[sched] Iniciando (agendado/catch-up): now=%d start=%d end=%s grace=%ds",
            sod, startSod, stopSod and tostring(stopSod) or "—", grace))
          fired_today[i]._fired = true
          local ok, err = pcall(run_start_for, i)
          if not ok then log("Erro ao iniciar slot:", tostring(err)) end
        elseif inWindow and not beforeEnd then
          log(string.format("[sched] Skip start: já passou do fim (now=%d >= end=%d).", sod, stopSod))
        end
      end

      if fired_today[i] and not fired_today[i]._stopFired and en then
        local stopSod = en.h*3600 + en.mi*60 + en.se
        if sod == stopSod then
          fired_today[i]._stopFired = true
          local ok, err = pcall(run_stop_for, i)
          if not ok then log("Erro ao encerrar slot:", tostring(err)) end
        end
      end
    end
  end
end

------------------------------------------------------------
-- Teste 10s
------------------------------------------------------------
local function test_slot(idx)
  local s = slots[idx]; if not s then return end
  if (not s.rtmpUrl or s.rtmpUrl=="") or (not s.streamKey or s.streamKey=="") then
    log("⚠️ Preencha URL e Chave antes de testar (slot #"..idx..")."); return
  end
  if streaming_active() then log("⛔ Já transmitindo — teste cancelado."); return end
  log("Aplicando serviço RTMP (teste)…")
  apply_rtmp_service(s.rtmpUrl, s.streamKey, s.authUser, s.authPass)

  if s.cdScene and s.cdScene~="" then safe_switch(s.cdScene, nil) end
  log("Iniciando stream de teste (10s)…"); start_stream()
  start_countdown(10, s.cdTextSrc, s.liveScene, tonumber(s.transitionMs or 300) or 300)
  stop_state = { left = 10 }; obs.timer_remove(stop_tick); obs.timer_add(stop_tick, 1000)
end

------------------------------------------------------------
-- Export / Import
------------------------------------------------------------
local function export_json(path)
  if not path or path=="" then log("Defina 'Exportar para (caminho)'"); return end
  save_slots_to_settings()
  local f = io.open(path, "wb"); if not f then log("Falha ao abrir:", path); return end
  f:write(SETTINGS.slots_json or "{}"); f:close()
  log("Exportado:", path)
end

local function import_json(path)
  if not path or path=="" then log("Defina 'Importar de (caminho)'"); return end
  local f = io.open(path, "rb"); if not f then log("Falha ao abrir:", path); return end
  local txt = f:read("*a"); f:close()
  local ok, obj = pcall(json_decode, txt)
  if not ok or type(obj)~="table" then log("JSON inválido em:", path); return end
  SETTINGS.slots_json = txt
  load_slots_from_settings()
  log("Importado:", path)
end

------------------------------------------------------------
-- UI
------------------------------------------------------------
local function write_slot_props(props, i, scenes, texts)
  local pfx = "slot_"..i.."_"
  local grp = obs.obs_properties_create()

  obs.obs_properties_add_bool(grp, pfx.."active", "Ativo")
  obs.obs_properties_add_text(grp, pfx.."name", "Nome", obs.OBS_TEXT_DEFAULT)

  obs.obs_properties_add_text(grp, pfx.."start", "Início (HH:MM ou HH:MM:SS)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_text(grp, pfx.."end",   "Fim (HH:MM ou HH:MM:SS)",    obs.OBS_TEXT_DEFAULT)

  local function add_list(id,label,items)
    local l = obs.obs_properties_add_list(grp, id, label, obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
    obs.obs_property_list_add_string(l, "(nenhuma)", "")
    for _,n in ipairs(items) do obs.obs_property_list_add_string(l, n, n) end
  end
  add_list(pfx.."cdScene", "Cena Cronômetro", scenes)

  local tl = obs.obs_properties_add_list(grp, pfx.."cdTextSrc", "Fonte Texto (contador)", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING)
  obs.obs_property_list_add_string(tl, "(nenhuma)", "")
  for _,n in ipairs(texts) do obs.obs_property_list_add_string(tl, n, n) end
  obs.obs_properties_add_int(grp, pfx.."cdSeconds", "Segundos do contador", 0, 3600, 1)

  add_list(pfx.."liveScene", "Cena Ao Vivo", scenes)
  obs.obs_properties_add_int(grp, pfx.."transitionMs", "Transição (ms)", 0, 10000, 50)

  add_list(pfx.."closingScene", "Cena Encerramento", scenes)
  obs.obs_properties_add_int(grp, pfx.."delayBeforeStopSec", "Aguardar antes de Stop (s)", 0, 600, 1)

  obs.obs_properties_add_text(grp, pfx.."rtmpUrl",   "RTMP URL",   obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_text(grp, pfx.."streamKey", "RTMP Chave", obs.OBS_TEXT_PASSWORD)
  obs.obs_properties_add_text(grp, pfx.."authUser",  "RTMP Usuário (opcional)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_text(grp, pfx.."authPass",  "RTMP Senha (opcional)",   obs.OBS_TEXT_PASSWORD)

  obs.obs_properties_add_group(props, "grp_"..i, "Slot "..i, obs.OBS_GROUP_NORMAL, grp)
end

function script_description()
  return table.concat({
    "Agendador Missão Live (Lua) V 1.3",
    "@Todos os direitos reservados",
  },"\n")
end

function script_defaults(settings)
  obs.obs_data_set_default_bool(settings, "enabled", true)
  obs.obs_data_set_default_int(settings,  "grace_min", 3)
  obs.obs_data_set_default_int(settings,  "selected_slot", 1)
  obs.obs_data_set_default_string(settings,"export_path","")
  obs.obs_data_set_default_string(settings,"import_path","")
  -- defaults de slots no espelho JSON
  local t = {}
  for i=1,MAX_SLOTS do t[tostring(i)] = default_slot(i) end
  obs.obs_data_set_default_string(settings,"slots_json", json_encode(t))
end

function script_load(settings)
  SETTINGS.enabled       = obs.obs_data_get_bool(settings, "enabled")
  SETTINGS.grace_min     = obs.obs_data_get_int(settings,  "grace_min")
  SETTINGS.selected_slot = obs.obs_data_get_int(settings,  "selected_slot")
  SETTINGS.export_path   = obs.obs_data_get_string(settings,"export_path")
  SETTINGS.import_path   = obs.obs_data_get_string(settings,"import_path")
  SETTINGS.slots_json    = obs.obs_data_get_string(settings,"slots_json")
  load_slots_from_settings()
  obs.timer_add(scheduler_tick, 1000)
  log("carregado")
end

function script_update(settings)
  SETTINGS.enabled       = obs.obs_data_get_bool(settings, "enabled")
  SETTINGS.grace_min     = obs.obs_data_get_int(settings,  "grace_min")
  SETTINGS.selected_slot = obs.obs_data_get_int(settings,  "selected_slot")
  SETTINGS.export_path   = obs.obs_data_get_string(settings,"export_path")
  SETTINGS.import_path   = obs.obs_data_get_string(settings,"import_path")

  -- ler os 10 slots da UI
  for i=1,MAX_SLOTS do
    local pfx = "slot_"..i.."_"
    slots[i] = slots[i] or default_slot(i)
    slots[i].active      = obs.obs_data_get_bool(settings, pfx.."active")
    slots[i].name        = obs.obs_data_get_string(settings, pfx.."name")
    slots[i].start       = obs.obs_data_get_string(settings, pfx.."start")
    slots[i]["end"]      = obs.obs_data_get_string(settings, pfx.."end")
    slots[i].cdScene     = obs.obs_data_get_string(settings, pfx.."cdScene")
    slots[i].cdTextSrc   = obs.obs_data_get_string(settings, pfx.."cdTextSrc")
    slots[i].cdSeconds   = obs.obs_data_get_int(settings,    pfx.."cdSeconds")
    slots[i].liveScene   = obs.obs_data_get_string(settings, pfx.."liveScene")
    slots[i].transitionMs= obs.obs_data_get_int(settings,    pfx.."transitionMs")
    slots[i].closingScene= obs.obs_data_get_string(settings, pfx.."closingScene")
    slots[i].delayBeforeStopSec = obs.obs_data_get_int(settings, pfx.."delayBeforeStopSec")
    slots[i].rtmpUrl     = obs.obs_data_get_string(settings, pfx.."rtmpUrl")
    slots[i].streamKey   = obs.obs_data_get_string(settings, pfx.."streamKey")
    slots[i].authUser    = obs.obs_data_get_string(settings, pfx.."authUser")
    slots[i].authPass    = obs.obs_data_get_string(settings, pfx.."authPass")
  end
  save_slots_to_settings()
end

function script_unload()
  obs.timer_remove(scheduler_tick)
  obs.timer_remove(cd_tick)
  obs.timer_remove(stop_tick)
end

function script_properties()
  local props = obs.obs_properties_create()

  obs.obs_properties_add_bool(props, "enabled", "Ativar agendador")
  obs.obs_properties_add_int(props,  "grace_min", "Tolerância p/ abrir atrasado (min)", 0, 120, 1)

  local scenes = list_scenes()
  local texts  = list_text_sources()

  for i=1,MAX_SLOTS do write_slot_props(props, i, scenes, texts) end

  obs.obs_properties_add_int(props, "selected_slot", "Slot para Teste (índice)", 1, MAX_SLOTS, 1)
  obs.obs_properties_add_button(props, "btn_test", "🧪 Testar slot (10s)", function()
    local idx = SETTINGS.selected_slot
    if idx < 1 or idx > MAX_SLOTS then log("Selecione um slot válido."); return false end
    test_slot(idx); return true
  end)

  obs.obs_properties_add_text(props, "export_path", "Exportar para (caminho de arquivo)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_button(props, "btn_export", "💾 Exportar JSON", function() export_json(SETTINGS.export_path); return true end)

  obs.obs_properties_add_text(props, "import_path", "Importar de (caminho de arquivo)", obs.OBS_TEXT_DEFAULT)
  obs.obs_properties_add_button(props, "btn_import", "📥 Importar JSON", function() import_json(SETTINGS.import_path); return true end)

  return props
end

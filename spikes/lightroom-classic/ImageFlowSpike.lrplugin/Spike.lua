-- All experiments of the ImageFlow Lightroom Classic spike. Every experiment appends JSON lines to
-- ~/Documents/ImageFlowSpike/log.jsonl; `analyze.mjs` summarizes them. See ../README.md.
local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrBinding = import 'LrBinding'
local LrDate = import 'LrDate'
local LrDialogs = import 'LrDialogs'
local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrFunctionContext = import 'LrFunctionContext'
local LrHttp = import 'LrHttp'
local LrMD5 = import 'LrMD5'
local LrPathUtils = import 'LrPathUtils'
local LrShell = import 'LrShell'
local LrTasks = import 'LrTasks'
local LrView = import 'LrView'

local Spike = { state = { generation = 0, watching = false } }

---------------------------------------------------------------------------------------------------
-- Logging and a minimal JSON encoder (the SDK has none).
---------------------------------------------------------------------------------------------------

function Spike.dir()
  local dir = LrPathUtils.child(LrPathUtils.getStandardFilePath('documents'), 'ImageFlowSpike')
  LrFileUtils.createAllDirectories(dir)
  return dir
end

local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
local function quote(text)
  local escaped = text:gsub('[%c"\\]', function(c) return escapes[c] or string.format('\\u%04x', c:byte()) end)
  return '"' .. escaped .. '"'
end

local function isArray(table_)
  local count = 0
  for key in pairs(table_) do
    if type(key) ~= 'number' then return false end
    count = count + 1
  end
  return count == #table_
end

-- Objects are written with sorted keys, so equal tables give equal text (used for fingerprints).
local function encode(value, depth)
  depth = depth or 0
  local kind = type(value)
  if kind == 'string' then return quote(value) end
  if kind == 'number' then
    if value ~= value or value == math.huge or value == -math.huge then return 'null' end
    return tostring(value)
  end
  if kind == 'boolean' then return tostring(value) end
  if kind == 'table' then
    if depth > 8 then return '"<deep>"' end
    if isArray(value) then
      local parts = {}
      for i = 1, #value do parts[i] = encode(value[i], depth + 1) end
      return '[' .. table.concat(parts, ',') .. ']'
    end
    local keys = {}
    for key in pairs(value) do keys[#keys + 1] = tostring(key) end
    table.sort(keys)
    local parts = {}
    for _, key in ipairs(keys) do
      local item = value[key]
      if item == nil then item = value[tonumber(key)] end
      parts[#parts + 1] = quote(key) .. ':' .. encode(item, depth + 1)
    end
    return '{' .. table.concat(parts, ',') .. '}'
  end
  if kind == 'nil' then return 'null' end
  return quote(tostring(value))
end
Spike.encode = encode

local function hex(digest)
  if #digest ~= 16 then return digest end
  return (digest:gsub('.', function(c) return string.format('%02x', c:byte()) end))
end
local function fingerprint(value) return hex(LrMD5.digest(encode(value))) end

--- JPEG bytes without APPn and COM segments. Lightroom writes a fresh xmpMM:DocumentID and xmp:MetadataDate into
--- every export, whatever the metadata option, so only the image data can be compared between renders.
local function imageData(bytes)
  if bytes:byte(1) ~= 0xFF or bytes:byte(2) ~= 0xD8 then return bytes end
  local parts, i = { bytes:sub(1, 2) }, 3
  while i + 3 <= #bytes do
    local marker = bytes:byte(i + 1)
    if marker == 0xDA then parts[#parts + 1] = bytes:sub(i) break end
    local length = bytes:byte(i + 2) * 256 + bytes:byte(i + 3)
    if not ((marker >= 0xE0 and marker <= 0xEF) or marker == 0xFE) then parts[#parts + 1] = bytes:sub(i, i + 1 + length) end
    i = i + 2 + length
  end
  return table.concat(parts)
end

function Spike.log(entry)
  entry.t = LrDate.currentTime() -- seconds since 2001-01-01 GMT, the epoch of lastEditTime
  entry.at = LrDate.timeToUserFormat(entry.t, '%Y-%m-%d %H:%M:%S')
  local file = io.open(LrPathUtils.child(Spike.dir(), 'log.jsonl'), 'a')
  if file then
    file:write(encode(entry), '\n')
    file:close()
  end
end

local function now() return LrDate.currentTime() end

--- Runs an experiment in an async task and logs any error instead of losing it.
function Spike.runTask(name)
  LrTasks.startAsyncTask(function()
    local ok, err = LrTasks.pcall(Spike[name])
    if not ok then
      Spike.log({ kind = 'error', experiment = name, message = tostring(err) })
      LrDialogs.message('ImageFlow Spike: ' .. name .. ' failed', tostring(err), 'critical')
    end
  end)
end

---------------------------------------------------------------------------------------------------
-- Shared helpers
---------------------------------------------------------------------------------------------------

local candidateKeys = {
  'uuid', 'editCount', 'lastEditTime', 'croppedDimensions', 'dimensions', 'isCropped', 'orientation', 'Orientation',
  'rating', 'pickStatus', 'fileSize', 'fileFormat', 'isVirtualCopy', 'copyName', 'countVirtualCopies', 'aspectRatioCache',
  'width', 'height',
}

--- The keys of `candidates` that batchGetRawMetadata accepts, each tried alone because one bad key fails a whole call.
local function workingKeys(catalog, photos, candidates)
  local working, rejected = {}, {}
  for _, key in ipairs(candidates) do
    local ok, result = LrTasks.pcall(catalog.batchGetRawMetadata, catalog, photos, { key })
    if ok and type(result) == 'table' then working[#working + 1] = key else rejected[#rejected + 1] = key .. ': ' .. tostring(result) end
  end
  return working, rejected
end

local function parseSize(value)
  if type(value) == 'table' then return value.width, value.height end
  if type(value) == 'string' then
    local w, h = value:match('(%d+)%s*[xX×]%s*(%d+)')
    return tonumber(w), tonumber(h)
  end
end

local function name(photo)
  local ok, result = LrTasks.pcall(photo.getFormattedMetadata, photo, 'fileName')
  return ok and result or '?'
end

local function targets()
  local catalog = LrApplication.activeCatalog()
  local photos = catalog:getTargetPhotos()
  if #photos == 0 then error('Select at least one photo.') end
  return catalog, photos
end

---------------------------------------------------------------------------------------------------
-- 1 and 2. Watch: which actions change editCount, lastEditTime and croppedDimensions? (Experiment 1 and 2)
---------------------------------------------------------------------------------------------------

local developMarkers = { 'MaskGroupBasedCorrections', 'RetouchAreas', 'GradientBasedCorrections', 'PaintBasedCorrections', 'CircularGradientBasedCorrections' }

local function developInfo(photo, before)
  local ok, settings = LrTasks.pcall(photo.getDevelopSettings, photo)
  if not ok or type(settings) ~= 'table' then return { error = tostring(settings) } end
  local count = 0
  local present = {}
  for key in pairs(settings) do count = count + 1 end
  for _, marker in ipairs(developMarkers) do
    local value = settings[marker]
    if value ~= nil then present[marker] = type(value) == 'table' and #value or tostring(value) end
  end
  -- Which top-level develop settings changed since the last snapshot, so a run needs no markers to be readable.
  local changedSettings
  if before and before.settings then
    changedSettings = {}
    local seen = {}
    for key, value in pairs(settings) do
      seen[key] = true
      if encode(value) ~= encode(before.settings[key]) then changedSettings[#changedSettings + 1] = key end
    end
    for key in pairs(before.settings) do
      if not seen[key] then changedSettings[#changedSettings + 1] = key end
    end
    table.sort(changedSettings)
  end
  return { hash = fingerprint(settings), keys = count, present = present, changedSettings = changedSettings, settings = settings }
end

--- Log entry for a develop snapshot, without the full settings table.
local function developSummary(info)
  if not info then return nil end
  return { hash = info.hash, keys = info.keys, present = info.present, changedSettings = info.changedSettings, changed = info.changed, error = info.error }
end

function Spike.watchStart()
  local catalog, photos = targets()
  local keys = workingKeys(catalog, photos, { 'uuid', 'editCount', 'lastEditTime', 'croppedDimensions', 'isCropped', 'rating', 'pickStatus' })
  Spike.state.generation = Spike.state.generation + 1
  Spike.state.watching = true
  local generation = Spike.state.generation
  local interval = 1
  Spike.log({ kind = 'watch-start', photos = #photos, keys = keys, interval = interval })

  local previous, develop = {}, {}
  local ticks, spent, slowest = 0, 0, 0
  while Spike.state.watching and Spike.state.generation == generation do
    local started = now()
    local ok, data = LrTasks.pcall(catalog.batchGetRawMetadata, catalog, photos, keys)
    local took = now() - started
    ticks, spent = ticks + 1, spent + took
    if took > slowest then slowest = took end
    if not ok then
      Spike.log({ kind = 'error', experiment = 'watch', message = tostring(data) })
    else
      for _, photo in ipairs(photos) do
        local row = data[photo]
        if row then
          local uuid = row.uuid or tostring(photo)
          local before = previous[uuid]
          if not before then
            develop[uuid] = developInfo(photo)
            Spike.log({ kind = 'initial', uuid = uuid, file = name(photo), values = row, develop = developSummary(develop[uuid]) })
          else
            local changed = {}
            local any = false
            for _, key in ipairs(keys) do
              -- Compare encoded values: croppedDimensions is a table, a new one on every call.
              if encode(row[key]) ~= encode(before[key]) then
                changed[key] = { before[key], row[key] }
                any = true
              end
            end
            if any then
              local visual = changed.editCount or changed.lastEditTime or changed.croppedDimensions
              local info
              if visual then
                info = developInfo(photo, develop[uuid])
                info.changed = develop[uuid] ~= nil and info.hash ~= develop[uuid].hash
                develop[uuid] = info
              end
              local lag
              if row.lastEditTime then lag = now() - row.lastEditTime end
              Spike.log({ kind = 'change', uuid = uuid, file = name(photo), changed = changed, lag = lag, develop = developSummary(info) })
            end
          end
          previous[uuid] = row
        end
      end
    end
    if ticks % 60 == 0 then
      Spike.log({ kind = 'watch-tick', ticks = ticks, averageSeconds = spent / ticks, slowestSeconds = slowest })
    end
    LrTasks.sleep(interval)
  end
  Spike.log({ kind = 'watch-stop', ticks = ticks, averageSeconds = ticks > 0 and spent / ticks or 0, slowestSeconds = slowest })
end

function Spike.watchStop()
  Spike.state.watching = false
  Spike.log({ kind = 'watch-stop-requested' })
end

function Spike.marker()
  LrFunctionContext.callWithContext('marker', function(context)
    local factory = LrView.osFactory()
    local properties = LrBinding.makePropertyTable(context)
    properties.label = ''
    local result = LrDialogs.presentModalDialog({
      title = 'ImageFlow Spike: marker',
      contents = factory:column({
        bind_to_object = properties,
        spacing = factory:control_spacing(),
        factory:static_text({ title = 'Describe the action you are about to do (for example: exposure slider +1):' }),
        factory:edit_field({ value = LrView.bind('label'), width_in_chars = 50 }),
      }),
      actionVerb = 'Add marker',
    })
    if result == 'ok' then Spike.log({ kind = 'marker', label = properties.label }) end
  end)
end

---------------------------------------------------------------------------------------------------
-- 4. Probe keys and identity (Experiment 6, and the orientation key spelling)
---------------------------------------------------------------------------------------------------

function Spike.probe()
  local catalog, photos = targets()
  local working, rejected = workingKeys(catalog, photos, candidateKeys)
  local version = LrApplication.versionTable()
  Spike.log({ kind = 'probe-keys', lightroom = version, catalogPath = catalog:getPath(), working = working, rejected = rejected })
  local data = catalog:batchGetRawMetadata(photos, working)
  for _, photo in ipairs(photos) do
    local row = data[photo] or {}
    local found = row.uuid and catalog:findPhotoByUuid(row.uuid)
    Spike.log({
      kind = 'identity', file = name(photo), path = photo:getRawMetadata('path'), values = row,
      croppedDimensionsType = type(row.croppedDimensions), resolvesByUuid = found ~= nil and found == photo,
    })
  end
end

---------------------------------------------------------------------------------------------------
-- 5. Benchmark batchGetRawMetadata (Experiment 3)
---------------------------------------------------------------------------------------------------

function Spike.benchBatch()
  local catalog = LrApplication.activeCatalog()
  local all = catalog:getAllPhotos()
  Spike.log({ kind = 'bench-batch-start', catalogPhotos = #all })
  local keys = workingKeys(catalog, { all[1] }, { 'uuid', 'editCount', 'lastEditTime', 'croppedDimensions', 'isCropped' })
  for _, size in ipairs({ 50, 500, 2000, 10000 }) do
    if #all >= size then
      local subset = {}
      for i = 1, size do subset[i] = all[i] end
      local times = {}
      for run = 1, 5 do
        local started = now()
        catalog:batchGetRawMetadata(subset, keys)
        times[run] = now() - started
        LrTasks.yield()
      end
      table.sort(times)
      -- The same photos one by one, to check the claim that the batch call is much faster.
      local started = now()
      for i = 1, math.min(size, 500) do subset[i]:getRawMetadata('editCount') end
      Spike.log({ kind = 'bench-batch', photos = size, minSeconds = times[1], medianSeconds = times[3], maxSeconds = times[5],
        singleCallsSeconds = now() - started, singleCalls = math.min(size, 500) })
    end
  end
  -- Stress for the UI: 200 back-to-back calls over the largest subset. Watch whether Lightroom's UI stutters.
  local size = math.min(#all, 2000)
  local subset = {}
  for i = 1, size do subset[i] = all[i] end
  local started = now()
  for _ = 1, 200 do
    catalog:batchGetRawMetadata(subset, keys)
    LrTasks.yield()
  end
  Spike.log({ kind = 'bench-batch-stress', photos = size, calls = 200, totalSeconds = now() - started })
  LrDialogs.message('ImageFlow Spike', 'Batch benchmark finished. See the log.', 'info')
end

---------------------------------------------------------------------------------------------------
-- 6. Benchmark renders (Experiment 4 and 7)
---------------------------------------------------------------------------------------------------

local function exportSettings(folder, base, mode)
  local settings = {
    LR_export_destinationType = 'specificFolder',
    LR_export_destinationPathPrefix = folder,
    LR_export_useSubfolder = false,
    LR_collisionHandling = 'overwrite',
    LR_renamingTokensOn = true,
    LR_tokens = '{{custom_token}}',
    LR_tokenCustomString = base,
    LR_extensionCase = 'lowercase',
    LR_format = 'JPEG',
    LR_export_colorSpace = 'sRGB',
    LR_export_bitDepth = 8,
    LR_minimizeEmbeddedMetadata = true,
    LR_outputSharpeningOn = false,
    LR_useWatermark = false,
    LR_reimportExportedPhoto = false,
    LR_includeVideoFiles = false,
    LR_size_units = 'pixels',
  }
  if mode == 'preview' then
    settings.LR_jpeg_quality = 0.86
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = 'wh'
    settings.LR_size_maxWidth = 1400
    settings.LR_size_maxHeight = 1400
    settings.LR_size_doNotEnlarge = true
  else
    settings.LR_jpeg_quality = 0.95
    settings.LR_size_doConstrain = false
  end
  return settings
end

local function readAll(path)
  local content = LrFileUtils.readFile(path)
  return content
end

--- Pixel size of a rendered file, through macOS `sips`.
local function pixelSize(path)
  local output = LrPathUtils.child(Spike.dir(), 'sips.txt')
  LrFileUtils.delete(output)
  LrTasks.execute(string.format('/usr/bin/sips -g pixelWidth -g pixelHeight "%s" > "%s" 2>&1', path, output))
  local text = readAll(output) or ''
  return tonumber(text:match('pixelWidth: (%d+)')), tonumber(text:match('pixelHeight: (%d+)'))
end

--- One render of one photo; returns the result table that is logged.
local function render(catalog, photo, mode, label)
  local folder = LrPathUtils.child(LrPathUtils.child(Spike.dir(), 'renders'), mode)
  LrFileUtils.createAllDirectories(folder)
  local path = LrPathUtils.child(folder, label .. '.jpg')
  LrFileUtils.delete(path)
  local started = now()
  local session = LrExportSession({ photosToExport = { photo }, exportSettings = exportSettings(folder, label, mode) })
  session:doExportOnCurrentTask()
  local seconds = now() - started
  if not LrFileUtils.exists(path) then return { mode = mode, label = label, seconds = seconds, error = 'no file at ' .. path } end
  local content = readAll(path)
  local width, height = pixelSize(path)
  return { mode = mode, label = label, seconds = seconds, bytes = content and #content or 0, md5 = content and hex(LrMD5.digest(content)), imageMd5 = content and hex(LrMD5.digest(imageData(content))), width = width, height = height, path = path }
end

function Spike.benchRender()
  local catalog, photos = targets()
  for index = 1, math.min(3, #photos) do
    local photo = photos[index]
    local row = catalog:batchGetRawMetadata({ photo }, { 'uuid', 'croppedDimensions', 'editCount' })[photo] or {}
    local uuid = row.uuid or ('photo' .. index)
    local cw, ch = parseSize(row.croppedDimensions)
    local first = render(catalog, photo, 'preview', uuid .. '-a')
    local second = render(catalog, photo, 'preview', uuid .. '-b')
    local full = render(catalog, photo, 'full', uuid)
    local editCountAfter = catalog:batchGetRawMetadata({ photo }, { 'editCount' })[photo]
    Spike.log({
      kind = 'bench-render', file = name(photo), uuid = uuid, croppedDimensions = row.croppedDimensions, croppedWidth = cw, croppedHeight = ch,
      editCountBefore = row.editCount, editCountAfter = editCountAfter and editCountAfter.editCount,
      preview = first, previewAgain = second, identicalPreviewBytes = first.md5 ~= nil and first.md5 == second.md5,
      identicalPreviewImageData = first.imageMd5 ~= nil and first.imageMd5 == second.imageMd5, full = full,
      fullMatchesCropped = full.width ~= nil and cw ~= nil and full.width == cw and full.height == ch,
    })
  end
  LrDialogs.message('ImageFlow Spike', 'Render benchmark finished. See the log.', 'info')
end

---------------------------------------------------------------------------------------------------
-- 7. Loopback HTTP (Experiment 5). Start `node server.mjs` first.
---------------------------------------------------------------------------------------------------

function Spike.loopback()
  local base = 'http://127.0.0.1:7421'
  local headers = { { field = 'Authorization', value = 'Bearer spike-token' }, { field = 'Content-Type', value = 'application/json' } }
  local times, statuses = {}, {}
  for i = 1, 20 do
    local started = now()
    local body, response = LrHttp.post(base .. '/ping', encode({ i = i }), headers, 'POST', 5)
    times[i] = now() - started
    statuses[i] = response and response.status or 'none'
    if i == 1 then Spike.log({ kind = 'loopback-first', body = body, status = response and response.status }) end
  end
  table.sort(times)
  Spike.log({ kind = 'loopback-ping', calls = 20, minSeconds = times[1], medianSeconds = times[10], maxSeconds = times[20], firstStatus = statuses[1] })

  -- A long poll must not stop other plugin tasks: count ticks of a second task while a 10 s request is pending.
  local ticks, finished = 0, false
  LrTasks.startAsyncTask(function()
    while not finished do
      LrTasks.sleep(0.5)
      ticks = ticks + 1
    end
  end)
  local started = now()
  local body, response = LrHttp.get(base .. '/poll?hold=10', headers, 30)
  local seconds = now() - started
  finished = true
  Spike.log({ kind = 'loopback-longpoll', seconds = seconds, ticksDuring = ticks, expectedTicks = math.floor(seconds / 0.5), status = response and response.status, body = body })

  -- Wrong token must be refused (checks that the header reaches the server at all).
  local _, denied = LrHttp.get(base .. '/secret', { { field = 'Authorization', value = 'Bearer wrong' } }, 5)
  Spike.log({ kind = 'loopback-auth', status = denied and denied.status })
  LrDialogs.message('ImageFlow Spike', 'Loopback tests finished. See the log.', 'info')
end

--- Logs the mask and retouch structures of the selected photos (which mask types getDevelopSettings exposes).
---------------------------------------------------------------------------------------------------
-- 9. Batch export (ADR section 4): one LrExportSession over many photos, a print-sized pass,
-- cancelling mid-batch, and an edit made while the batch renders.
---------------------------------------------------------------------------------------------------

local function revisions(catalog, photos)
  local data = catalog:batchGetRawMetadata(photos, { 'uuid', 'editCount', 'lastEditTime' })
  local result = {}
  for _, photo in ipairs(photos) do
    local row = data[photo] or {}
    result[photo] = { uuid = row.uuid, revision = tostring(row.lastEditTime) .. ':' .. tostring(row.editCount) }
  end
  return result
end

local function emptyFolder(folder)
  if LrFileUtils.exists(folder) then LrFileUtils.delete(folder) end
  LrFileUtils.createAllDirectories(folder)
  return folder
end

local function countFiles(folder)
  local count = 0
  for _ in LrFileUtils.files(folder) do count = count + 1 end
  return count
end

--- A ticker task: the longest gap between 0.25 s sleeps shows how much the batch starves other plugin tasks.
local function startTicker()
  local ticker = { running = true, maxGap = 0, ticks = 0 }
  LrTasks.startAsyncTask(function()
    local last = now()
    while ticker.running do
      LrTasks.sleep(0.25)
      local t = now()
      if t - last > ticker.maxGap then ticker.maxGap = t - last end
      last, ticker.ticks = t, ticker.ticks + 1
    end
  end)
  return ticker
end

--- Renders `photos` in one session. Options: settings mode, longEdge (print size), stopAfter (cancel test).
local function batchPass(catalog, photos, label, options)
  local folder = emptyFolder(LrPathUtils.child(LrPathUtils.child(Spike.dir(), 'renders'), 'batch-' .. label))
  local settings = exportSettings(folder, 'x', options.mode or 'full')
  settings.LR_tokens = '{{image_name}}'
  settings.LR_collisionHandling = 'rename'
  if options.longEdge then
    settings.LR_size_doConstrain = true
    settings.LR_size_resizeType = 'longEdge'
    settings.LR_size_maxWidth = options.longEdge
    settings.LR_size_maxHeight = options.longEdge
    settings.LR_size_doNotEnlarge = true
  end
  local before = revisions(catalog, photos)
  local ticker = startTicker()
  local started = now()
  local session = LrExportSession({ photosToExport = photos, exportSettings = settings })
  local results, index, stopped = {}, 0, false
  for _, rendition in session:renditions() do
    index = index + 1
    local ok, pathOrMessage = rendition:waitForRender()
    local photo = rendition.photo
    local after = revisions(catalog, { photo })[photo]
    local entry = { index = index, file = name(photo), uuid = before[photo] and before[photo].uuid, ok = ok, at = now() - started,
      revisionBefore = before[photo] and before[photo].revision, revisionAfter = after.revision }
    entry.revisionChanged = entry.revisionBefore ~= entry.revisionAfter
    if ok and LrFileUtils.exists(pathOrMessage) then
      local content = readAll(pathOrMessage)
      entry.bytes = content and #content
      entry.imageMd5 = content and hex(LrMD5.digest(imageData(content)))
      entry.width, entry.height = pixelSize(pathOrMessage)
      entry.path = pathOrMessage
    else
      entry.error = tostring(pathOrMessage)
    end
    results[#results + 1] = entry
    if options.stopAfter and index >= options.stopAfter then
      stopped = true
      break
    end
  end
  local loopSeconds = now() - started
  local summary = { kind = 'batch-export', label = label, photos = #photos, rendered = #results, seconds = loopSeconds,
    perPhoto = #results > 0 and loopSeconds / #results or nil, longEdge = options.longEdge, maxTaskGap = ticker.maxGap }
  if stopped then
    -- Does Lightroom keep rendering after the loop is left? Count files for 20 s.
    local counts = {}
    for i = 1, 10 do
      LrTasks.sleep(2)
      counts[i] = countFiles(folder)
    end
    summary.cancel = { stoppedAfter = options.stopAfter, filesAtStop = #results, filesOver20s = counts,
      hasCancelMethod = type(session.cancel) == 'function' }
  end
  ticker.running = false
  local bytes = 0
  for _, entry in ipairs(results) do bytes = bytes + (entry.bytes or 0) end
  summary.totalBytes = bytes
  summary.renditions = results
  Spike.log(summary)
  return results
end

function Spike.batchExport()
  local catalog = LrApplication.activeCatalog()
  local selected = catalog:getTargetPhotos()
  if #selected < 2 then error('Select at least 2 photos (about 20 is ideal).') end
  -- The active photo goes last, so there is time to edit it while the batch runs.
  local active = catalog:getTargetPhoto()
  local photos = {}
  for i = 1, math.min(#selected, 20) do
    if selected[i] ~= active then photos[#photos + 1] = selected[i] end
  end
  photos[#photos + 1] = active
  Spike.log({ kind = 'batch-export-start', photos = #photos, editTarget = name(active) })

  LrDialogs.message('ImageFlow Spike: batch export',
    'Pass 1 renders ' .. #photos .. ' photos at full size when you click OK.\n\nWhile it runs, switch to Develop and change the exposure of the active photo (' .. name(active) .. '), which renders last. Then leave Lightroom alone until the final message.', 'info')
  local full = batchPass(catalog, photos, 'full', {})

  -- Did the edited photo render with the old or the new settings? Render it again now and compare image data.
  local last = full[#full]
  if last and last.imageMd5 then
    local again = batchPass(catalog, { active }, 'recheck', {})
    Spike.log({ kind = 'batch-export-edit', file = last.file, revisionChangedDuringBatch = last.revisionChanged,
      sameImageAsRenderNow = again[1] and again[1].imageMd5 == last.imageMd5 })
  end

  batchPass(catalog, photos, 'print-a4', { longEdge = 3508 }) -- A4 long edge at 300 DPI
  batchPass(catalog, photos, 'cancel', { stopAfter = 3 })
  LrDialogs.message('ImageFlow Spike', 'Batch export finished. See the log.', 'info')
end

function Spike.dumpDevelop()
  local _, photos = targets()
  for _, photo in ipairs(photos) do
    local settings = photo:getDevelopSettings() or {}
    local entry = { kind = 'develop-dump', file = name(photo), uuid = photo:getRawMetadata('uuid') }
    for _, marker in ipairs(developMarkers) do entry[marker] = settings[marker] end
    Spike.log(entry)
  end
end

function Spike.reveal()
  LrShell.revealInShell(Spike.dir())
end

---------------------------------------------------------------------------------------------------
-- 10. Thumbnail callbacks (F-057): how often, how fast and how large requestJpegThumbnail answers, especially
-- for a photo that has no preview of its current develop settings yet. The product plugin keeps the first answer.
---------------------------------------------------------------------------------------------------

--- Pixel size from a JPEG's SOF segment, walking the segments rather than searching the bytes.
local function jpegSize(bytes)
  if type(bytes) ~= 'string' or bytes:byte(1) ~= 0xFF or bytes:byte(2) ~= 0xD8 then return nil end
  local position = 3
  while position + 8 <= #bytes do
    if bytes:byte(position) ~= 0xFF then return nil end
    local marker = bytes:byte(position + 1)
    if marker == 0xD8 or marker == 0x01 or (marker >= 0xD0 and marker <= 0xD7) then position = position + 2
    else
      local length = bytes:byte(position + 2) * 256 + bytes:byte(position + 3)
      if marker >= 0xC0 and marker <= 0xCF and marker ~= 0xC4 and marker ~= 0xC8 and marker ~= 0xCC then
        local height = bytes:byte(position + 5) * 256 + bytes:byte(position + 6)
        local width = bytes:byte(position + 7) * 256 + bytes:byte(position + 8)
        return width, height
      end
      if marker == 0xDA then return nil end
      position = position + 2 + length
    end
  end
end

-- As the product plugin asks (resources/ImageFlow.lrplugin/Catalog.lua).
local thumbnailEdge = 1400
-- Wait at most this long in all, and this long after the latest answer once every photo has one.
local thumbnailWait, thumbnailQuiet = 90, 15

local function thumbnailCallbacks(edit)
  local catalog, photos = targets()
  local run = 'thumbs-' .. LrDate.timeToUserFormat(now(), '%Y%m%d-%H%M%S') .. (edit and '-edited' or '-as-is')
  local folder = LrPathUtils.child(Spike.dir(), run)
  LrFileUtils.createAllDirectories(folder)
  if edit then
    for _, photo in ipairs(photos) do
      if not photo:getRawMetadata('isVirtualCopy') then error('10b edits only virtual copies: ' .. name(photo) .. ' is not one.') end
    end
    -- A small exposure change gives each photo develop settings Lightroom has no preview of yet.
    catalog:withWriteAccessDo('ImageFlow Spike: nudge exposure', function()
      for _, photo in ipairs(photos) do
        local settings = photo:getDevelopSettings() or {}
        photo:applyDevelopSettings({ Exposure2012 = (tonumber(settings.Exposure2012) or 0) + 0.05 })
      end
    end, { timeout = 30 })
  end
  Spike.log({ kind = 'thumbs-start', run = run, edited = edit, photos = #photos, probe = 2 })
  local labels, uuids = {}, {}
  for index, photo in ipairs(photos) do labels[index] = name(photo); uuids[index] = photo:getRawMetadata('uuid') end
  local start, last, requests, pending = now(), now(), {}, #photos
  -- Lightroom answers outside this task, where SDK calls that yield fail: the callback only records, and the
  -- answers are written and logged after the wait.
  local answers, received = {}, {}
  for index, photo in ipairs(photos) do
    answers[index] = 0
    local function answer(jpeg, problem)
      answers[index] = answers[index] + 1
      if answers[index] == 1 then pending = pending - 1 end
      last = now()
      received[#received + 1] = { index = index, n = answers[index], at = last, jpeg = jpeg, problem = problem }
    end
    local ok, request = LrTasks.pcall(function() return photo:requestJpegThumbnail(thumbnailEdge, thumbnailEdge, answer) end)
    -- Held until the end: a request Lightroom's collector takes back is never answered.
    if ok then requests[index] = request else answer(nil, request) end
  end
  while now() - start < thumbnailWait and (pending > 0 or now() - last < thumbnailQuiet) do LrTasks.sleep(0.05) end
  for _, got in ipairs(received) do
    local entry = { kind = 'thumbs-answer', run = run, file = labels[got.index], uuid = uuids[got.index], n = got.n,
      ms = math.floor((got.at - start) * 1000 + 0.5), problem = got.problem and tostring(got.problem) or nil }
    if type(got.jpeg) == 'string' and #got.jpeg > 0 then
      entry.bytes = #got.jpeg
      entry.width, entry.height = jpegSize(got.jpeg)
      entry.saved = string.format('%02d-%s-%d.jpg', got.index, (labels[got.index]:gsub('[^%w%-]', '_')), got.n)
      local file = io.open(LrPathUtils.child(folder, entry.saved), 'wb')
      if file then file:write(got.jpeg); file:close() end
    end
    Spike.log(entry)
  end
  local counts = {}
  for index = 1, #photos do counts[#counts + 1] = answers[index] end
  Spike.log({ kind = 'thumbs-end', run = run, seconds = now() - start, answersPerPhoto = counts, held = #requests })
  LrDialogs.message('ImageFlow Spike', 'Thumbnail callbacks finished (probe 2, ' .. run .. '). Answers per photo: ' .. table.concat(counts, ', '), 'info')
end

--- 10c: asks for thumbnails of the selected photos every 0.2 s for `watchSeconds`, while the user edits them in
--- Develop and goes back to Library, as on 2026-11-27. Every distinct answer is saved, with the module and the
--- photo's develop hash at the time it was asked for and when it came.
local watchSeconds, roundWait = 180, 10

function Spike.thumbnailsWatch()
  local _, photos = targets()
  local run = 'thumbs-' .. LrDate.timeToUserFormat(now(), '%Y%m%d-%H%M%S') .. '-watch'
  local folder = LrPathUtils.child(Spike.dir(), run)
  LrFileUtils.createAllDirectories(folder)
  local labels, uuids, seen = {}, {}, {}
  for index, photo in ipairs(photos) do labels[index] = name(photo); uuids[index] = photo:getRawMetadata('uuid') end
  local function developHash(photo)
    local ok, settings = LrTasks.pcall(photo.getDevelopSettings, photo)
    return ok and type(settings) == 'table' and fingerprint(settings) or nil
  end
  local function module()
    local ok, value = LrTasks.pcall(LrApplicationView.getCurrentModuleName)
    return ok and value or nil
  end
  Spike.log({ kind = 'thumbs-watch-start', run = run, photos = #photos, probe = 4 })
  LrDialogs.showBezel('ImageFlow Spike: watching thumbnails for ' .. watchSeconds .. ' s. Edit the photos in Develop now.', 4)
  local start, round, saved = now(), 0, 0
  while now() - start < watchSeconds do
    round = round + 1
    local asked, askedModule, hashes, received, requests, pending = now(), module(), {}, {}, {}, #photos
    for index, photo in ipairs(photos) do
      hashes[index] = developHash(photo)
      local answered = false
      local function answer(jpeg, problem)
        if not answered then answered = true; pending = pending - 1 end
        received[#received + 1] = { index = index, at = now(), jpeg = jpeg, problem = problem }
      end
      local ok, request = LrTasks.pcall(function() return photo:requestJpegThumbnail(thumbnailEdge, thumbnailEdge, answer) end)
      if ok then requests[index] = request else answer(nil, request) end
    end
    while pending > 0 and now() - asked < roundWait do LrTasks.sleep(0.05) end
    local answeredModule = module()
    for _, got in ipairs(received) do
      local photo = photos[got.index]
      local entry = { kind = 'thumbs-watch-answer', run = run, round = round, file = labels[got.index], uuid = uuids[got.index],
        ms = math.floor((got.at - asked) * 1000 + 0.5), sinceStart = math.floor(got.at - start), askedIn = askedModule, answeredIn = answeredModule,
        hashAsked = hashes[got.index], hashNow = developHash(photo), problem = got.problem and tostring(got.problem) or nil }
      if type(got.jpeg) == 'string' and #got.jpeg > 0 then
        entry.bytes = #got.jpeg
        entry.width, entry.height = jpegSize(got.jpeg)
        entry.md5 = hex(LrMD5.digest(got.jpeg))
        local key = got.index .. ':' .. entry.md5
        if not seen[key] then
          seen[key] = true
          saved = saved + 1
          entry.saved = string.format('%02d-r%03d-%s.jpg', got.index, round, (labels[got.index]:gsub('[^%w%-]', '_')))
          local file = io.open(LrPathUtils.child(folder, entry.saved), 'wb')
          if file then file:write(got.jpeg); file:close() end
        end
      end
      Spike.log(entry)
    end
    LrTasks.sleep(0.2)
  end
  Spike.log({ kind = 'thumbs-watch-end', run = run, rounds = round, saved = saved })
  LrDialogs.message('ImageFlow Spike', 'Thumbnail watch finished (probe 4, ' .. run .. '): ' .. round .. ' rounds, ' .. saved .. ' distinct pictures saved.', 'info')
end

function Spike.thumbnailsAsIs() thumbnailCallbacks(false) end
function Spike.thumbnailsEdited() thumbnailCallbacks(true) end

return Spike

-- Directory comparison logic (no git required)
-- Compares two directories and returns a git-like status result
-- WARNING: Synchronous recursive scan - large directory trees may block Neovim.
-- Directories/files matching explorer.file_filter.ignore are pruned during the
-- scan (not just hidden afterwards), so ignored trees like node_modules are
-- never walked.
local M = {}

local uv = vim.loop
local glob = require("codediff.core.glob")

local function normalize_dir(path)
  local abs = vim.fn.fnamemodify(path, ":p")
  abs = abs:gsub("\\", "/")
  if abs:sub(-1) == "/" then
    abs = abs:sub(1, -2)
  end
  return abs
end

local function scan_dir(root, ignore_patterns)
  local files = {}

  local function recurse(current, rel_prefix)
    local handle = uv.fs_scandir(current)
    if not handle then
      return
    end

    while true do
      local name, t = uv.fs_scandir_next(handle)
      if not name then
        break
      end

      local abs = current .. "/" .. name
      local rel = rel_prefix ~= "" and (rel_prefix .. "/" .. name) or name

      if t == "directory" then
        if not glob.is_ignored_dir(rel, ignore_patterns) then
          recurse(abs, rel)
        end
      elseif t == "file" then
        if not glob.matches_any_pattern(rel, ignore_patterns) then
          local stat = uv.fs_stat(abs) or {}
          files[rel] = {
            path = rel,
            abs = abs,
            size = stat.size,
          }
        end
      end
    end
  end

  recurse(root, "")
  return files
end

local function is_modified(a, b)
  if not a or not b then
    return false
  end
  if a.size ~= b.size then
    return true
  end

  local fd_a = uv.fs_open(a.abs, "r", 0)
  if not fd_a then
    return true
  end

  local fd_b = uv.fs_open(b.abs, "r", 0)
  if not fd_b then
    uv.fs_close(fd_a)
    return true
  end

  local offset = 0
  local chunk_size = 65536

  while true do
    local chunk_a = uv.fs_read(fd_a, chunk_size, offset)
    local chunk_b = uv.fs_read(fd_b, chunk_size, offset)

    if chunk_a == nil or chunk_b == nil then
      uv.fs_close(fd_a)
      uv.fs_close(fd_b)
      return true
    end

    if chunk_a ~= chunk_b then
      uv.fs_close(fd_a)
      uv.fs_close(fd_b)
      return true
    end

    if #chunk_a == 0 then
      break
    end

    offset = offset + #chunk_a
  end

  uv.fs_close(fd_a)
  uv.fs_close(fd_b)
  return false
end

-- Compare two directories and return a git-like status_result.
-- dir1 = "original", dir2 = "modified"
-- opts.ignore_patterns: glob patterns to skip while scanning
--   (defaults to explorer.file_filter.ignore from the user config)
-- NOTE: Modification detection compares file content with readblob.
function M.diff_directories(dir1, dir2, opts)
  opts = opts or {}
  local ignore_patterns = opts.ignore_patterns
  if ignore_patterns == nil then
    local explorer_config = require("codediff.config").options.explorer or {}
    local file_filter = explorer_config.file_filter or {}
    ignore_patterns = file_filter.ignore or {}
  end

  local root1 = normalize_dir(dir1)
  local root2 = normalize_dir(dir2)

  local files1 = scan_dir(root1, ignore_patterns)
  local files2 = scan_dir(root2, ignore_patterns)

  local result = {
    unstaged = {},
    staged = {},
    conflicts = {}, -- Empty for dir mode, but consistent with git status shape
  }

  local seen = {}

  for path, meta1 in pairs(files1) do
    local meta2 = files2[path]
    if not meta2 then
      table.insert(result.unstaged, {
        path = path,
        status = "D",
      })
    else
      seen[path] = true
      if is_modified(meta1, meta2) then
        table.insert(result.unstaged, {
          path = path,
          status = "M",
        })
      end
    end
  end

  for path, _ in pairs(files2) do
    if not seen[path] then
      table.insert(result.unstaged, {
        path = path,
        status = "A",
      })
    end
  end

  table.sort(result.unstaged, function(a, b)
    return a.path < b.path
  end)

  return {
    status_result = result,
    root1 = root1,
    root2 = root2,
  }
end

return M

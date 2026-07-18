local M = {}

local glob = require("codediff.core.glob")

-- Re-exported from codediff.core.glob (shared with the dir-mode scanner)
M.glob_to_pattern = glob.glob_to_pattern
M.matches_any_pattern = glob.matches_any_pattern

-- Filter files based on explorer.file_filter config
-- Returns files that should be shown (not ignored)
function M.apply(files, ignore_patterns)
  if not ignore_patterns or #ignore_patterns == 0 then
    return files
  end

  local filtered = {}
  for _, file in ipairs(files) do
    if not M.matches_any_pattern(file.path, ignore_patterns) then
      filtered[#filtered + 1] = file
    end
  end

  return filtered
end

return M

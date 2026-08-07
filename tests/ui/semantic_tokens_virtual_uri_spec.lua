-- Test: virtual (codediff://) URIs are not announced to servers that can't take them
--
-- Regression: apply_semantic_tokens sent textDocument/didOpen for the virtual side
-- of a diff to whichever server was attached to the real buffer. Servers that
-- resolve URIs to filesystem paths can crash on that rather than reject it --
-- tsgo panics with `vfs: path "" is not absolute` and the process dies, so every
-- diff of a TypeScript file killed the language server.

describe("Semantic tokens virtual URI guard", function()
  local semantic = require("codediff.ui.semantic_tokens")
  local compat = require("codediff.core.compat")
  local config = require("codediff.config")

  local notified
  local real_notify, real_request, real_get_clients
  local allowed_before

  -- Buffer names must be unique across the whole test run, hence the counter
  local seq = 0
  local function next_id()
    seq = seq + 1
    return seq
  end

  -- Buffer whose name carries the codediff:// scheme, so vim.uri_from_bufnr
  -- yields a non-file URI exactly as it does for the left pane of a real diff
  local function make_virtual_buf()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, "codediff:///home/u/repo///abc123/src/app" .. next_id() .. ".ts")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "const x = 1" })
    return buf
  end

  local function make_real_buf()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, "/home/u/repo/src/real" .. next_id() .. ".ts")
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "const x = 2" })
    vim.bo[buf].filetype = "typescript"
    return buf
  end

  before_each(function()
    -- vim.lsp lazy-loads submodules through an __index metamethod; touch the one
    -- apply_semantic_tokens probes before we start assigning into vim.lsp below,
    -- otherwise the stub trips the lazy loader mid-require
    local _ = vim.lsp.semantic_tokens

    notified = {}
    allowed_before = config.options.diff.semantic_tokens_clients

    real_notify, real_request = compat.lsp_notify, compat.lsp_request
    real_get_clients = vim.lsp.get_clients

    compat.lsp_notify = function(_, method, params)
      table.insert(notified, { method = method, uri = params.textDocument.uri })
    end
    -- Never invoke the handler: we only care about what got sent
    compat.lsp_request = function() end

    vim.lsp.get_clients = function()
      return {
        {
          name = "tsgo",
          offset_encoding = "utf-8",
          server_capabilities = {
            semanticTokensProvider = { legend = { tokenTypes = {}, tokenModifiers = {} } },
          },
        },
      }
    end
  end)

  after_each(function()
    compat.lsp_notify, compat.lsp_request = real_notify, real_request
    vim.lsp.get_clients = real_get_clients
    config.options.diff.semantic_tokens_clients = allowed_before
  end)

  it("does not send didOpen for a virtual URI to a client that has not opted in", function()
    config.options.diff.semantic_tokens_clients = {}

    local ok = semantic.apply_semantic_tokens(make_virtual_buf(), make_real_buf())

    assert.equal(false, ok, "should decline when no client may take the virtual URI")
    assert.equal(0, #notified, "must not notify the server about a codediff:// URI")
  end)

  -- The crash that survived the first fix: an unnamed scratch pane yields the
  -- 7-character URI "file://", which passed a plain file:// scheme check
  it("does not send didOpen for an unnamed buffer", function()
    config.options.diff.semantic_tokens_clients = {}

    local unnamed = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(unnamed, 0, -1, false, { "const x = 1" })
    assert.equal("file://", vim.uri_from_bufnr(unnamed), "precondition: degenerate URI")

    local ok = semantic.apply_semantic_tokens(unnamed, make_real_buf())

    assert.equal(false, ok, "should decline a buffer with no name")
    assert.equal(0, #notified, "must not notify the server about an empty path")
  end)

  it("does not send didOpen for an unnamed buffer even when the client is allowlisted", function()
    config.options.diff.semantic_tokens_clients = { "tsgo" }

    local unnamed = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(unnamed, 0, -1, false, { "const x = 1" })

    semantic.apply_semantic_tokens(unnamed, make_real_buf())

    assert.equal(0, #notified, "an empty path is useless to every server")
  end)

  it("sends didOpen for a virtual URI once the client is allowlisted", function()
    config.options.diff.semantic_tokens_clients = { "tsgo" }

    semantic.apply_semantic_tokens(make_virtual_buf(), make_real_buf())

    assert.equal(1, #notified, "opted-in client should receive the virtual file")
    assert.equal("textDocument/didOpen", notified[1].method)
    assert.is_truthy(notified[1].uri:match("^codediff:"), "should carry the virtual URI")
  end)

  it("still sends didOpen for a real file side regardless of the allowlist", function()
    config.options.diff.semantic_tokens_clients = {}

    semantic.apply_semantic_tokens(make_real_buf(), make_real_buf())

    assert.equal(1, #notified, "a file:// URI is always safe to announce")
    assert.is_truthy(notified[1].uri:match("^file://"), "should carry the file URI")
  end)

  it("picks an allowed client even when a disallowed one sorts first", function()
    config.options.diff.semantic_tokens_clients = { "lua_ls" }

    local caps = { semanticTokensProvider = { legend = { tokenTypes = {}, tokenModifiers = {} } } }
    vim.lsp.get_clients = function()
      return {
        { name = "tsgo", offset_encoding = "utf-8", server_capabilities = caps },
        { name = "lua_ls", offset_encoding = "utf-8", server_capabilities = caps },
      }
    end

    semantic.apply_semantic_tokens(make_virtual_buf(), make_real_buf())

    assert.equal(1, #notified, "should fall through to the allowlisted client")
  end)
end)

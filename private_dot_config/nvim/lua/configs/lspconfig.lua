-- Native LSP config (Neovim 0.11+): vim.lsp.config / vim.lsp.enable instead of
-- the old require('lspconfig').xxx.setup{}. Server names follow nvim-lspconfig's
-- lsp/ dir. Completion capabilities come from blink.cmp.

local ok_blink, blink = pcall(require, "blink.cmp")
local capabilities = ok_blink and blink.get_lsp_capabilities() or vim.lsp.protocol.make_client_capabilities()

-- defaults applied to every server
vim.lsp.config("*", {
	capabilities = capabilities,
})

vim.lsp.config("lua_ls", {
	settings = {
		Lua = {
			diagnostics = { globals = { "vim" } },
			workspace = { checkThirdParty = false },
		},
	},
})

require("configs.cspell").setup()

-- gopls (via golang.org/x/tools/go/packages) auto-uses any `gopackagesdriver` on
-- PATH when GOPACKAGESDRIVER is unset. A Bazel gopackagesdriver installed via brew
-- returns empty output for plain go.mod repos ->
-- "packages.Load error: unexpected end of JSON input" and no LSP features.
-- Force plain `go list`.
vim.lsp.config("gopls", {
	cmd_env = { GOPACKAGESDRIVER = "off" },
})

-- Some repos split real vs mocked code with `//go:build test` / `//go:build !test`
-- and run their tests with `go test -tags=test`. gopls sees one tag set at a
-- time, so the wrong one gives "No packages found" / no LSP for a file.
-- Auto-switch per buffer (on attach and on BufEnter):
--   //go:build with `!test`  -> default tags
--   //go:build with `test`   -> -tags=test
--   *_test.go                -> -tags=test
--   anything else            -> keep current (compiles either way; avoids reloads)
-- :GoplsTestTag flips it by hand until the next auto-switch.
local function gopls_has_test_tag(client)
	local flags = vim.tbl_get(client.settings or {}, "gopls", "buildFlags") or {}
	return vim.tbl_contains(flags, "-tags=test")
end

local function gopls_set_test_tag(client, enable)
	if gopls_has_test_tag(client) == enable then
		return
	end
	local s = vim.deepcopy(client.settings or {})
	s.gopls = s.gopls or {}
	s.gopls.buildFlags = enable and { "-tags=test" } or {}
	client.settings = s
	client:notify("workspace/didChangeConfiguration", { settings = s })
end

-- true = needs -tags=test, false = needs default, nil = either works
local function gopls_buf_wants_test_tag(buf)
	for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, 40, false)) do
		if l:match("^package%s") then
			break
		end
		local expr = l:match("^//go:build%s+(.*)")
		if expr then
			if expr:find("!%s*test%f[^%w_]") then
				return false
			end
			if expr:find("%f[%w_]test%f[^%w_]") then
				return true
			end
			break
		end
	end
	if vim.api.nvim_buf_get_name(buf):match("_test%.go$") then
		return true
	end
	return nil
end

local function gopls_auto_tag(buf)
	if vim.bo[buf].filetype ~= "go" then
		return
	end
	local want = gopls_buf_wants_test_tag(buf)
	if want == nil then
		return
	end
	for _, c in ipairs(vim.lsp.get_clients({ bufnr = buf, name = "gopls" })) do
		gopls_set_test_tag(c, want)
	end
end

local gopls_tag_group = vim.api.nvim_create_augroup("gopls_auto_test_tag", { clear = true })
vim.api.nvim_create_autocmd("LspAttach", {
	group = gopls_tag_group,
	callback = function(ev)
		gopls_auto_tag(ev.buf)
	end,
})
vim.api.nvim_create_autocmd("BufEnter", {
	group = gopls_tag_group,
	pattern = "*.go",
	callback = function(ev)
		gopls_auto_tag(ev.buf)
	end,
})

vim.api.nvim_create_user_command("GoplsTestTag", function()
	local clients = vim.lsp.get_clients({ bufnr = 0, name = "gopls" })
	if #clients == 0 then
		vim.notify("gopls is not attached to this buffer", vim.log.levels.WARN)
		return
	end
	local enable = not gopls_has_test_tag(clients[1])
	for _, c in ipairs(clients) do
		gopls_set_test_tag(c, enable)
	end
	vim.notify("gopls build tags: " .. (enable and "-tags=test" or "default"))
end, { desc = "Toggle gopls -tags=test for this buffer's gopls" })

local servers = { "lua_ls", "clangd", "gopls", "pyright", "bashls", "jq_ls", "cspell_ls" }
vim.lsp.enable(servers)

-- keymaps on attach
vim.api.nvim_create_autocmd("LspAttach", {
	group = vim.api.nvim_create_augroup("lsp_attach_keys", { clear = true }),
	callback = function(ev)
		local function m(lhs, rhs, desc, mode)
			vim.keymap.set(mode or "n", lhs, rhs, { buffer = ev.buf, desc = "lsp: " .. desc })
		end
		m("gd", vim.lsp.buf.definition, "goto definition")
		m("gD", vim.lsp.buf.declaration, "goto declaration")
		m("gi", vim.lsp.buf.implementation, "goto implementation")
		m("gr", vim.lsp.buf.references, "references")
		-- lean.nvim provides an interactive hover on K (lua/plugins/lean.lua)
		if vim.bo[ev.buf].filetype ~= "lean" then
			m("K", vim.lsp.buf.hover, "hover")
		end
		m("<leader>cr", vim.lsp.buf.rename, "rename")
		m("<leader>ca", vim.lsp.buf.code_action, "code action", { "n", "v" })
		m("[d", function()
			vim.diagnostic.jump({ count = -1 })
		end, "prev diagnostic")
		m("]d", function()
			vim.diagnostic.jump({ count = 1 })
		end, "next diagnostic")
	end,
})

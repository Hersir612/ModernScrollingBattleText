-- Profiles and rules: tools/allods-lua (allods-lua-guidelines, see VENDOR.txt).
--   globals   names this repository declares where discovery cannot see them
--   external  names another addon or library defines before this code runs
return require("tools.allods-lua.luacheck.allods").config({
	globals = {},
	external = {},
})

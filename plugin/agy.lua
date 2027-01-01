if vim.fn.has("nvim-0.9.0") ~= 1 then
  vim.api.nvim_err_writeln("agy.nvim requires Neovim >= 0.9.0")
  return
end

if vim.g.loaded_agy then
  return
end
vim.g.loaded_agy = 1

if vim.g.agy_auto_setup then
  vim.defer_fn(function()
    local opts = type(vim.g.agy_auto_setup) == "table" and vim.g.agy_auto_setup or {}
    require("agy").setup(opts)
  end, 0)
end

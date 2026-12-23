-- Only loaded in the Kitty window dedicated to this review.
local roots = vim.json.decode(vim.fn.readfile(vim.env.REVIEW_STATE)[1])
for index, root in ipairs(roots) do
  if index > 1 then
    vim.cmd.tabnew()
  end
  vim.cmd.tcd(vim.fn.fnameescape(root))
  vim.cmd.Git()
  vim.cmd.only()
  vim.t.review_root = root
end
vim.cmd.tabfirst()

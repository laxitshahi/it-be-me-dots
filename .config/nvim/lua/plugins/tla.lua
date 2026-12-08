return {
  {
    'tla.nvim',
    virtual = true,
    ft = { 'tla', 'cfg' },
    cmd = { 'TlaParse', 'TlaCheck', 'TlaGraph', 'TlaCfg', 'TlaStop' },
    opts = {
      -- backend = 'auto', -- 'auto' (PATH -> java jar -> nix) | 'path' | 'java' | 'nix'
      -- jar = vim.env.TLA2TOOLS_JAR,
      -- nix_pkg = 'nixpkgs#tlaplus18',
      -- parse_on_save = true,
    },
    config = function(_, opts)
      require('tla').setup(opts)
    end,
  },
}

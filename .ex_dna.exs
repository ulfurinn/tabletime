# Duplicate code detection, for both `mix ex_dna` and the check in `mix credo`:
# .credo.exs reads this file.
%{
  # Also match code that differs only in its literals or in how calls are piped.
  literal_mode: :abstract,
  normalize_pipes: true,
  # Ash resources declare much the same things; there's no function to extract.
  excluded_macros: [:use, :relationships, :pub_sub, :trigger]
}

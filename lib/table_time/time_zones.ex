defmodule TableTime.TimeZones do
  @moduledoc """
  IANA time zone names, for validation and for pickers.

  The names come from the tzdata release bundled with `tz`, read at compile
  time: every `Zone` and `Link` in an `Area/Location` form. Links matter,
  because tzdata merges zones with identical history since 1970 into links
  (`Europe/Stockholm` is a link to `Europe/Berlin`), and people look for
  their own city. Legacy names such as `US/Pacific` aren't listed, but
  `valid?/1` accepts them.
  """

  @regions ~w(africa antarctica asia australasia europe northamerica southamerica etcetera backward)
  @areas ~w(Africa America Antarctica Arctic Asia Atlantic Australia Europe Indian Pacific Etc)

  data_dir = Path.join(Tz.IanaDataDir.dir(), Tz.IanaDataDir.relevant_tzdata_dir_name())

  paths = Enum.map(@regions, &Path.join(data_dir, &1))

  for path <- paths, do: @external_resource(path)

  zone_or_link_name = fn line ->
    case String.split(line, ~r/\s+/, trim: true) do
      ["Zone", name | _] -> name
      ["Link", _target, name | _] -> name
      _ -> nil
    end
  end

  names =
    for path <- paths,
        line <- File.stream!(path),
        name = zone_or_link_name.(line),
        name != nil,
        [area | _] = String.split(name, "/"),
        area in @areas do
      name
    end

  @names names |> Enum.uniq() |> Enum.sort()

  @doc "IANA zone names in `Area/Location` form, sorted."
  @spec all() :: [String.t()]
  def all, do: @names

  @doc "Whether `name` is a time zone the time zone database knows."
  @spec valid?(term()) :: boolean()
  def valid?(name) when is_binary(name) do
    match?({:ok, _}, DateTime.now(name))
  end

  def valid?(_), do: false
end

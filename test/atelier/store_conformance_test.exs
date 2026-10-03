defmodule Atelier.StoreConformanceTest do
  @moduledoc "The in-process store, against the suite every store has to pass."

  use Atelier.Test.DataCase, async: false

  use Atelier.Test.StoreConformance,
    store: Atelier.Store.Ecto,
    world: &Atelier.Test.StoreWorld.build/0
end

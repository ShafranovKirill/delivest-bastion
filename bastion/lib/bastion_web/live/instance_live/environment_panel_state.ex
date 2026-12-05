defmodule BastionWeb.InstanceLive.EnvironmentPanelState do
  @moduledoc false

  defstruct content: "", request_id: nil, loaded?: false, open?: false

  def new, do: %__MODULE__{}

  def open(%__MODULE__{} = state), do: %{state | open?: true}
  def close(%__MODULE__{} = state), do: %{state | open?: false}

  def request(%__MODULE__{} = state, id),
    do: %{state | request_id: id, open?: true}

  def loaded(%__MODULE__{} = state, content),
    do: %{state | content: content, request_id: nil, loaded?: true}

  def failed(%__MODULE__{} = state), do: %{state | request_id: nil}
  def change(%__MODULE__{} = state, content), do: %{state | content: content}

  def recover(%__MODULE__{} = state, content),
    do: %{state | content: content, request_id: nil, loaded?: true, open?: true}
end

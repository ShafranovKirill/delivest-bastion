defmodule Bastion.Nodes.Events do
  @topic "managed_nodes"

  def topic, do: @topic
  def broadcast, do: Phoenix.PubSub.broadcast(Bastion.PubSub, @topic, :nodes_updated)
end

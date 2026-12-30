defmodule Bastion.ManagedInstances.OperationLock do
  @moduledoc "Serializes creation DNS advancement and cancellation on the legacy key."

  def with_lock(operation_id, fun) when is_function(fun, 0) do
    :global.trans({{Bastion.ManagedInstances, operation_id}, self()}, fun)
  end
end

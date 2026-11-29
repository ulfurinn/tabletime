defmodule TableTime.Accounts do
  use Ash.Domain,
    otp_app: :table_time

  resources do
    resource TableTime.Accounts.Token
    resource TableTime.Accounts.User
  end
end

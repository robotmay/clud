defmodule CludWeb.ErrorJSONTest do
  use CludWeb.ConnCase, async: true

  test "renders 404" do
    assert CludWeb.ErrorJSON.render("404.json", %{}) == %{errors: %{detail: "Not Found"}}
  end

  test "renders 500" do
    assert CludWeb.ErrorJSON.render("500.json", %{}) ==
             %{errors: %{detail: "Internal Server Error"}}
  end
end

# frozen_string_literal: true

require "test_helper"

class ApplicationHelperTest < ActionView::TestCase
  test "file transfer size limit label shows whole mebibytes without a decimal" do
    stub_const(Nullroom::Config, :FILE_TRANSFER_SIZE_LIMIT_BYTES, 16 * 1024 * 1024) do
      assert_equal "16 MB", file_transfer_size_limit_label
    end
  end

  test "file transfer size limit label rounds a fraction to one decimal" do
    stub_const(Nullroom::Config, :FILE_TRANSFER_SIZE_LIMIT_BYTES, 2_621_440 + 100_000) do
      assert_equal "2.6 MB", file_transfer_size_limit_label
    end
  end
end

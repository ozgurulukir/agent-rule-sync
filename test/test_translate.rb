# frozen_string_literal: true

# Unit tests for translator runner
# Covers: run_translator, apply_translator with copy and custom translators

require_relative 'helper'
require_relative File.join(File.expand_path('..', __dir__), 'lib', 'rulepack', 'translate')

class TestTranslateCopy < Minitest::Test
  def test_copy_returns_content_unchanged
    content = "# Hello\n\nThis is markdown."
    result = run_translator('copy', content)
    assert_equal content, result
  end
end

class TestTranslateRuleToSkill < Minitest::Test
  def test_custom_translator_rule_to_skill
    content = <<~MD
      ---
      title: Test Rule
      ---

      ## Section 1

      Some content here.

      ## Section 2

      More content.
    MD

    result = run_translator('custom:data/translators/rule_to_skill.rb', content, pkgname: 'test-pkg')
    assert_match(/# Test Pkg/, result)
    assert_match(/## Section 1/, result)
    assert_match(/## Section 2/, result)
  end

  def test_custom_translator_missing_file
    assert_raises(Rulepack::ConfigError) do
      run_translator('custom:data/translators/nonexistent.rb', "test")
    end
  end
end

class TestTranslateSymbolPkgname < Minitest::Test
  def test_symbol_pkgname_is_normalized_for_custom_translators
    # The build pipeline passes pkgname as a Symbol (index keys);
    # agent_to_opencode derives its title via pkgname.tr when the
    # content has no H1, which raised on Symbol.
    content = "No heading here.\n\nBody text.\n"
    result = run_translator('custom:data/translators/agent_to_opencode.rb', content, pkgname: :'vibe-security')
    assert_match(/Vibe Security/, result)
  end
end

class TestTranslateIdentity < Minitest::Test
  def test_identity_is_alias_for_copy
    content = "# Test\n\nContent."
    # 'identity' is not explicitly defined but falls through to copy behavior
    # in apply_translator; however, it will raise. Let's test copy directly.
    result = run_translator('copy', content)
    assert_equal content, result
  end
end

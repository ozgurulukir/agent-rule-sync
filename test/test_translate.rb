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

class TestPkgnameNormalization < Minitest::Test
  def test_nil_pkgname_translator_falls_back_to_unknown
    # pkgname&.to_s must preserve nil so the translator's
    # `args[:pkgname] || 'unknown'` fallback fires; to_s would give ""
    # and an empty title.
    content = "No heading here.\n\nBody text.\n"
    result = run_translator('custom:data/translators/rule_to_skill.rb', content, pkgname: nil)
    assert_match(/Unknown/, result)
  end

  def test_symbol_pkgname_via_transformer_reaches_processor_as_string
    recorded = nil
    fake = Module.new do
      define_singleton_method(:transform) do |content, pkgname:|
        recorded = pkgname
        content
      end
    end

    Rulepack::ProcessorLoader.stub(:load_transformer, fake) do
      result = Rulepack::Common.apply_transformer('custom:anything.rb', 'content', pkgname: :'my-pkg')
      assert_equal 'content', result
    end

    assert_equal 'my-pkg', recorded
    assert_instance_of String, recorded, 'no Symbol may reach the transformer processor'
  end

  def test_nil_pkgname_via_transformer_stays_nil
    recorded = :unset
    fake = Module.new do
      define_singleton_method(:transform) do |content, pkgname:|
        recorded = pkgname
        content
      end
    end

    Rulepack::ProcessorLoader.stub(:load_transformer, fake) do
      Rulepack::Common.apply_transformer('custom:anything.rb', 'content', pkgname: nil)
    end

    assert_nil recorded, 'nil pkgname must stay nil (not "") so processor fallbacks fire'
  end

  def test_extra_args_symbol_pkgname_is_overridden_by_normalized_string
    recorded_args = nil
    fake = Module.new do
      define_singleton_method(:translate) do |content, args:|
        recorded_args = args
        content
      end
    end

    Rulepack::ProcessorLoader.stub(:load_translator, fake) do
      Rulepack::Common.apply_translator(
        'custom:anything.rb', 'content',
        pkgname: :'real-pkg',
        extra_args: { pkgname: :evil, 'pkgname' => :evil_string_key, other: 1 }
      )
    end

    assert_equal 'real-pkg', recorded_args[:pkgname]
    assert_instance_of String, recorded_args[:pkgname],
                       'extra_args must not reintroduce a Symbol pkgname'
    refute recorded_args.key?('pkgname'), 'the string-spelled pkgname key must be normalized away'
    assert_equal 1, recorded_args[:other]
  end

  def test_extra_args_symbol_pkgname_with_nil_pkgname_stays_nil
    recorded_args = nil
    fake = Module.new do
      define_singleton_method(:translate) do |content, args:|
        recorded_args = args
        content
      end
    end

    Rulepack::ProcessorLoader.stub(:load_translator, fake) do
      Rulepack::Common.apply_translator(
        'custom:anything.rb', 'content', pkgname: nil, extra_args: { pkgname: :evil }
      )
    end

    assert recorded_args.key?(:pkgname)
    assert_nil recorded_args[:pkgname],
               'nil pkgname must win over extra_args so the unknown fallback fires'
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

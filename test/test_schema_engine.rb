# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../lib/rulepack/common'
require_relative '../lib/rulepack/schema_engine'

class TestSchemaEngine < Minitest::Test
  def setup
    @sample_content = <<~MD
      ---
      title: Test Rule
      version: 1.0
      ---
      # Rule Header
      Here is some text with emojis 🚀✨🔥 and normal text.
    MD
  end

  def test_no_format_profile
    result = Rulepack::SchemaEngine.apply(@sample_content, nil, 'directory')
    assert_equal @sample_content, result
  end

  def test_empty_format_profile
    result = Rulepack::SchemaEngine.apply(@sample_content, {}, 'directory')
    assert_equal @sample_content, result
  end

  def test_rules_strip_frontmatter
    profile = { rules: { frontmatter: 'strip' } }
    result = Rulepack::SchemaEngine.apply(@sample_content, profile, 'directory')
    refute_match(/---/, result)
    assert_match(/# Rule Header/, result)
    assert_match(/🚀✨🔥/, result) # Emojis should be kept
  end

  def test_skills_strip_emojis
    profile = { skills: { emoji_policy: 'strip' } }
    result = Rulepack::SchemaEngine.apply(@sample_content, profile, 'skill')
    assert_match(/---/, result) # Frontmatter should be kept
    refute_match(/🚀✨🔥/, result)
    assert_match(/Here is some text with emojis and normal text\./, result)
  end

  def test_emoji_strip_collapses_prose_spaces_but_preserves_fenced_code
    content = <<~MD
      Prose  with  double  spaces 🚀 here.
      ```ruby
      x  =  1
        indented  code
      ```
      After  fence  🚀 text.
    MD
    profile = { skills: { emoji_policy: 'strip' } }
    result = Rulepack::SchemaEngine.apply(content, profile, 'skill')
    assert_includes result, "Prose with double spaces here.\n"
    assert_includes result, "x  =  1\n"
    assert_includes result, "  indented  code\n"
    assert_includes result, "After fence text.\n"
    refute_match(/🚀/, result)
  end

  def test_both_strip_frontmatter_and_emojis
    profile = { rules: { frontmatter: 'strip', emoji_policy: 'strip' } }
    result = Rulepack::SchemaEngine.apply(@sample_content, profile, 'directory')
    refute_match(/---/, result)
    refute_match(/🚀✨🔥/, result)
    assert_match(/Here is some text with emojis and normal text\./, result)
  end

  def test_setext_heading_conversion
    content = <<~MD
      My Main Header
      ==============
      My Sub Header
      -------------
      Some regular text.

      ---
      A horizontal rule above.
    MD
    profile = { rules: { heading_style: 'atx' } }
    result = Rulepack::SchemaEngine.apply(content, profile, 'directory')
    assert_match(/^# My Main Header$/, result)
    assert_match(/^## My Sub Header$/, result)
    assert_match(/^---$/, result) # Horizontal rule should be kept as-is
  end

  def test_bullet_style_conversion
    content = <<~MD
      * Star Bullet
      + Plus Bullet
        * Nested Bullet
      - Already Dash Bullet
    MD
    profile = { rules: { bullet_style: 'dash' } }
    result = Rulepack::SchemaEngine.apply(content, profile, 'directory')
    assert_match(/^- Star Bullet$/, result)
    assert_match(/^- Plus Bullet$/, result)
    assert_match(/^\s+- Nested Bullet$/, result)
    assert_match(/^- Already Dash Bullet$/, result)
  end

  def test_max_heading_depth_capping
    content = <<~MD
      # H1
      ## H2
      ### H3
      #### H4
      ##### H5
    MD
    profile = { rules: { max_heading_depth: 3 } }
    result = Rulepack::SchemaEngine.apply(content, profile, 'directory')
    assert_match(/^# H1$/, result)
    assert_match(/^## H2$/, result)
    assert_match(/^### H3$/, result)
    assert_match(/^### H4$/, result)
    assert_match(/^### H5$/, result)
  end  # ─── Translator / transformer resolution (moved from test_build_pipeline) ─────

  def test_resolve_translator_uses_platform_registry_default
    platform_cfg = { type: 'skill', default_translator: 'custom:data/translators/rule_to_skill.rb' }

    result = Rulepack::SchemaEngine.resolve_translator(nil, 'crush', 'skill', platform_cfg)
    assert_equal 'custom:data/translators/rule_to_skill.rb', result
  end

  def test_resolve_translator_explicit_pkbuild_overrides_registry
    platform_cfg = { type: 'skill', default_translator: 'custom:data/translators/rule_to_skill.rb' }

    result = Rulepack::SchemaEngine.resolve_translator('custom:data/translators/my-translator.rb', 'crush', 'skill', platform_cfg)
    assert_equal 'custom:data/translators/my-translator.rb', result
  end

  def test_resolve_translator_returns_nil_when_no_default
    platform_cfg = { type: 'directory', default_translator: nil }

    result = Rulepack::SchemaEngine.resolve_translator(nil, 'opencode', 'directory', platform_cfg)
    assert_nil result
  end

  def test_resolve_transformer_uses_platform_registry_default
    platform_cfg = { type: 'skill', default_transformer: 'custom:data/transformers/my-transform.rb' }

    result = Rulepack::SchemaEngine.resolve_transformer(nil, 'crush', 'skill', platform_cfg)
    assert_equal 'custom:data/transformers/my-transform.rb', result
  end

  def test_resolve_transformer_falls_back_to_copy
    platform_cfg = { type: 'directory' }

    result = Rulepack::SchemaEngine.resolve_transformer(nil, 'opencode', 'directory', platform_cfg)
    assert_equal 'copy', result
  end
end

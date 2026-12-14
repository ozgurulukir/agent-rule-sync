# frozen_string_literal: true

require_relative 'processor_loader'

module Rulepack
  module Common
    module_function

    # Apply a transformer to content
    # transformer: 'copy', 'strip-frontmatter', or 'custom:/path/to/transformer.rb'
    def apply_transformer(transformer, content, pkgname:)
      case transformer
      when 'copy'
        content
      when 'strip-frontmatter'
        raise ArgumentError, "strip-frontmatter transformer is permanently removed. Frontmatter is handled automatically by the SchemaEngine via platform schema (frontmatter: strip). Remove the transformer field from your PKGBUILD."
      when /^custom:(.+)/
        processor = Rulepack::ProcessorLoader.load_transformer(transformer)
        # pkgname&.to_s preserves nil (processors fall back to 'unknown');
        # to_s would turn nil into "" and defeat that fallback. Symbols
        # from the build pipeline are normalized to String.
        processor.transform(content, pkgname: pkgname&.to_s)
      else
        raise Rulepack::ConfigError, "Unknown transformer: #{transformer}"
      end
    end

    # ─── Translate Layer ─────────────────────────────────────────────────────
    # Translator: platform-specific content conversion (markdown dialect, format family).
    # Runs BEFORE transformer. Translators read content + optional args, return translated content.
    # Built-in: 'copy' (identity), 'identity'
    # Custom: 'custom:<relative/path/to/translator.rb>' — must define Translator.translate(content, args: {})
    def apply_translator(translator_cfg, content, pkgname:, extra_args: {})
      return content unless translator_cfg

      case translator_cfg
      when 'copy', 'identity', nil
        content
      when /^custom:(.+)/
        processor = Rulepack::ProcessorLoader.load_translator(translator_cfg)
        # pkgname arrives as a Symbol from the build pipeline (index keys);
        # custom processors treat it as a String (pkgname.tr etc.).
        # pkgname&.to_s preserves nil so processors' `|| 'unknown'`
        # fallback fires. extra_args is merged FIRST and the normalized
        # pkgname LAST, so a Symbol pkgname smuggled in via extra_args
        # (under either key spelling) cannot reintroduce a Symbol.
        normalized_args = (extra_args || {}).dup
        normalized_args.delete(:pkgname)
        normalized_args.delete('pkgname')
        processor.translate(content, args: normalized_args.merge(pkgname: pkgname&.to_s))
      else
        raise Rulepack::ConfigError, "Unknown translator: #{translator_cfg}"
      end
    end
  end
end

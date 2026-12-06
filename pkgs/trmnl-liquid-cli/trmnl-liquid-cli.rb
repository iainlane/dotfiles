require "trmnl/liquid"
require "optparse"
require "json"
require "i18n"

VERSION = "0.3.0"

# ActionView helpers for the number/text filters (locale-aware pluralize, number_to_currency, ...).
# Same as TRMNL::Liquid.load :rails, which would also need the rails-i18n gem (and so railties).
require "trmnl/liquid/rails_helpers"

# Renders a TRMNL Liquid template.
#
# Markup and context are passed as file paths (not inline argv strings) so large
# payloads don't run into the OS argument size limit. Either one (not both) may be
# "-" to read from stdin.
#
# Examples:
#   trmnl-liquid-cli -i markup.liquid -C context.json
#   trmnl-liquid-cli -i markup.liquid -C - < context.json
#   trmnl-liquid-cli -i markup.liquid -C context.json --locale de
#
# markup.liquid is the combined markup (e.g. shared.liquid + full.liquid concatenated),
# context.json is the combined JSON context (plugin data + trmnl metadata).
#
# Locale precedence: --locale, then trmnl.user.locale from the context, then "en".

def fail_with(message, code = 1)
  warn "Error: #{message}"
  exit code
end

options = {}
parser = OptionParser.new do |opts|
  opts.banner = "Usage: trmnl-liquid-cli -i MARKUP_FILE -C CONTEXT_FILE\n" \
                "       (use - as a file name to read it from stdin)"
  opts.on("-iFILE", "--input=FILE", "--markup-file=FILE", "Path to the combined Liquid markup file (- for stdin)") { |v| options[:input] = v }
  opts.on("-CFILE", "--context-file=FILE", "Path to the combined JSON context file (- for stdin)") { |v| options[:context_file] = v }
  opts.on("-lLOCALE", "--locale=LOCALE", "i18n locale (default: trmnl.user.locale from context, else en)") { |v| options[:locale] = v }
  opts.on("-tTEMPLATE", "--template=TEMPLATE", "Removed: use -i/--markup-file") do
    fail_with("-t/--template was removed; write the markup to a file and pass -i FILE (or -i - for stdin)")
  end
  opts.on("-cJSON", "--context=JSON", "Removed: use -C/--context-file") do
    fail_with("-c/--context was removed; write the context to a file and pass -C FILE (or -C - for stdin)")
  end
  opts.on("-v", "--version", "Show version") do
    puts VERSION
    exit 0
  end
  opts.on("-h", "--help", "Show help") do
    puts opts
    exit 0
  end
end

if ARGV.empty?
  warn parser
  exit 1
end

begin
  parser.parse!(ARGV)
rescue OptionParser::ParseError => e
  fail_with(e.message)
end

fail_with("unexpected argument(s): #{ARGV.join(' ')}") unless ARGV.empty?

input = options[:input].to_s.strip
context_file = options[:context_file].to_s.strip

fail_with("missing markup. Provide -i FILE (or -i - for stdin)\n\n#{parser}") if input.empty?
fail_with("missing context. Provide -C FILE (or -C - for stdin)\n\n#{parser}") if context_file.empty?
fail_with("only one of -i and -C can read from stdin") if input == "-" && context_file == "-"

def read_source(path, label)
  if path == "-"
    $stdin.set_encoding(Encoding::UTF_8)
    $stdin.read
  else
    fail_with("#{label} file not found: #{path}") unless File.file?(path)
    File.read(path, encoding: Encoding::UTF_8)
  end
end

markup = read_source(input, "input")
vars_str = read_source(context_file, "context")

def deep_stringify_keys(obj)
  case obj
  when Hash
    obj.each_with_object({}) do |(k, v), h|
      h[k.to_s] = deep_stringify_keys(v)
    end
  when Array
    obj.map { |e| deep_stringify_keys(e) }
  else
    obj
  end
end

variables = begin
  JSON.parse(vars_str)
rescue JSON::ParserError => e
  fail_with("failed to parse context as JSON: #{e.message}", 2)
end

fail_with("context must decode to a JSON object/map", 2) unless variables.is_a?(Hash)

variables = deep_stringify_keys(variables)

def context_locale(data)
  trmnl = data.is_a?(Hash) ? data["trmnl"] : nil
  user = trmnl.is_a?(Hash) ? trmnl["user"] : nil
  user.is_a?(Hash) ? user["locale"] : nil
end

# Plain i18n without Rails: the same YAML files TRMNL::Liquid.load :rails would load
# (trmnl-i18n + rails-i18n), fetched by bin/fetch_locales.sh into locales/ next to this script.
I18n.load_path += Dir[File.join(__dir__, "locales", "**", "*.yml")]

requested_locale = options[:locale] || context_locale(variables) || "en"
locale = requested_locale.to_s.strip.to_sym
unless I18n.available_locales.include?(locale)
  warn "Warning: unknown locale #{requested_locale.inspect}, falling back to en"
  locale = :en
end

environment = TRMNL::Liquid.new
template = Liquid::Template.parse(markup, environment: environment)
rendered = I18n.with_locale(locale) { template.render(variables) }

print rendered

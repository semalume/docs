require "semalume"

catalog = Semalume::Catalog.new(data_dir: "build/artifacts")
stream = catalog.tokenize("ruby", "puts 1")
css = catalog.css(theme: "github", scope: "sourcecode")
runtime = catalog.runtime("ruby")
html = runtime.render_html("puts 1", theme_json: catalog.theme_json("github"))

puts stream.tokens.map(&:role).uniq
puts css
puts html

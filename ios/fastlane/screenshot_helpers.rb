require "json"

module ScreenshotHelpers
  DEFAULT_PRESETS = %w[iphone_69 iphone_63 ipad_13_landscape].freeze

  PRESETS = {
    "iphone_69" => {
      key: "iphone_69",
      label: "iPhone 6.9\"",
      prefix: "iPhone-6.9",
      orientation: "portrait",
      candidates: [
        "iPhone 17 Pro Max",
        "iPhone 16 Pro Max",
        "iPhone 15 Pro Max",
        "iPhone 14 Pro Max"
      ],
      fallback_pattern: /^iPhone.*Pro Max$/i
    },
    "iphone_65" => {
      key: "iphone_65",
      label: "iPhone 6.5\"",
      prefix: "iPhone-6.5",
      orientation: "portrait",
      candidates: [
        "iPhone 14 Plus",
        "iPhone 11 Pro Max",
        "iPhone XS Max"
      ],
      fallback_pattern: /^iPhone (14 Plus|11 Pro Max|XS Max)$/i
    },
    "iphone_63" => {
      key: "iphone_63",
      label: "iPhone 6.3\"",
      prefix: "iPhone-6.3",
      orientation: "portrait",
      candidates: [
        "iPhone 17 Pro",
        "iPhone 16 Pro",
        "iPhone 15 Pro",
        "iPhone 17",
        "iPhone 16"
      ],
      fallback_pattern: /^iPhone \d+ Pro$/i
    },
    "ipad_13" => {
      key: "ipad_13",
      label: "iPad 13\"",
      prefix: "iPad-13",
      orientation: "portrait",
      candidates: [
        "iPad Pro 13-inch (M5)",
        "iPad Pro 13-inch (M4)",
        "iPad Pro (12.9-inch) (6th generation)",
        "iPad Pro (12.9-inch) (5th generation)"
      ],
      fallback_pattern: /^iPad Pro.*(13-inch|12\.9-inch)/i
    },
    "ipad_13_landscape" => {
      key: "ipad_13_landscape",
      label: "iPad 13\" (Landscape)",
      prefix: "iPad-13-Landscape",
      orientation: "landscape",
      candidates: [
        "iPad Pro 13-inch (M5)",
        "iPad Pro 13-inch (M4)",
        "iPad Pro (12.9-inch) (6th generation)",
        "iPad Pro (12.9-inch) (5th generation)"
      ],
      fallback_pattern: /^iPad Pro.*(13-inch|12\.9-inch)/i
    }
  }.freeze

  # Accepted App Store Connect & Fastlane deliver screenshot dimensions (width x height, portrait & landscape).
  APP_STORE_DIMENSIONS = [
    [1320, 2868], [2868, 1320],
    [1290, 2796], [2796, 1290],
    [1260, 2736], [2736, 1260],
    [1284, 2778], [2778, 1284],
    [1242, 2688], [2688, 1242],
    [1206, 2622], [2622, 1206],
    [1179, 2556], [2556, 1179],
    [1170, 2532], [2532, 1170],
    [2064, 2752], [2752, 2064],
    [2048, 2732], [2732, 2048],
    [1668, 2420], [2420, 1668],
    [1668, 2388], [2388, 1668]
  ].freeze

  PNG_SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze

  def self.runtime_sort_key(runtime_id)
    match = runtime_id.to_s.match(/iOS-(\d+)(?:-(\d+))?(?:-(\d+))?/)
    return [-1, -1, -1] unless match
    [match[1].to_i, match[2].to_i, match[3].to_i]
  end

  def self.sanitize_prefix(name)
    name.to_s.gsub(/[^A-Za-z0-9._-]+/, "-").gsub(/^-+|-+$/, "")
  end

  def self.available_ios_devices(simctl_json)
    parsed = simctl_json.is_a?(String) ? JSON.parse(simctl_json) : simctl_json
    runtimes = (parsed["devices"] || {}).select { |k, _| k.include?("SimRuntime.iOS-") }
    sorted_runtimes = runtimes.sort_by { |k, _| runtime_sort_key(k) }.reverse

    devices = []
    sorted_runtimes.each do |runtime_id, list|
      Array(list).each do |dev|
        next unless dev["isAvailable"] == true
        devices << {
          name: dev["name"].to_s,
          udid: dev["udid"].to_s,
          state: dev["state"].to_s,
          runtime: runtime_id
        }
      end
    end
    devices
  end

  def self.resolve_targets(simctl_json, requested = DEFAULT_PRESETS)
    devices = available_ios_devices(simctl_json)
    targets = []
    warnings = []
    seen = {}

    Array(requested).map { |r| r.to_s.strip }.reject(&:empty?).each do |entry|
      preset = PRESETS[entry.downcase]
      matched = nil
      orientation = "portrait"
      prefix = nil
      label = entry

      if preset
        orientation = preset[:orientation]
        prefix = preset[:prefix]
        label = preset[:label]
        preset[:candidates].each do |candidate|
          matched = devices.find { |d| d[:name] == candidate }
          break if matched
        end
        matched ||= devices.find { |d| d[:name] =~ preset[:fallback_pattern] }
      else
        if entry.downcase.end_with?("@landscape")
          literal = entry[0..-11].strip
          orientation = "landscape"
        else
          literal = entry
        end
        matched = devices.find { |d| d[:name].casecmp?(literal) }
        prefix = sanitize_prefix(orientation == "landscape" ? "#{literal}-Landscape" : literal)
      end

      unless matched
        warnings << "No available iOS simulator matched '#{entry}'."
        next
      end

      dedup_key = "#{matched[:udid]}:#{orientation}"
      if seen[dedup_key]
        warnings << "Skipping duplicate simulator target '#{entry}' (already resolved to #{matched[:name]} / #{orientation})."
        next
      end
      seen[dedup_key] = true

      targets << {
        requested: entry,
        label: label,
        name: matched[:name],
        udid: matched[:udid],
        runtime: matched[:runtime],
        orientation: orientation,
        prefix: prefix
      }
    end

    { targets: targets, warnings: warnings }
  end

  def self.allowed_dimension?(width, height, orientation: nil)
    w = width.to_i
    h = height.to_i
    return false unless APP_STORE_DIMENSIONS.include?([w, h])
    return w > h if orientation == "landscape"
    return h > w if orientation == "portrait"
    true
  end

  def self.read_png_dimensions(path)
    bytes = File.binread(path, 24)
    return nil unless bytes && bytes.bytesize >= 24 && bytes[0, 8] == PNG_SIGNATURE
    return nil unless bytes[12, 4] == "IHDR".b
    bytes[16, 8].unpack("NN")
  end

  def self.validate_screenshots_dir(dir, expected_orientations: {})
    files = []
    errors = []
    return { files: files, errors: errors } unless Dir.exist?(dir)

    ordered_orientations = expected_orientations.sort_by { |prefix, _| -prefix.to_s.length }

    Dir.glob(File.join(dir, "**", "*.{png,PNG}")).sort.each do |path|
      dims = read_png_dimensions(path)
      unless dims
        errors << "#{path}: invalid PNG header"
        next
      end
      w, h = dims
      base = File.basename(path)
      expected_orientation = ordered_orientations.find { |prefix, _| base.start_with?("#{prefix}-") }&.last
      files << { path: path, width: w, height: h }
      unless allowed_dimension?(w, h, orientation: expected_orientation)
        hint = expected_orientation ? " (expected #{expected_orientation})" : ""
        errors << "#{path}: unsupported App Store screenshot size #{w}x#{h}#{hint}"
      end
    end

    { files: files, errors: errors }
  end
end

# Says whether this release goes to the App Store, as a GitHub step output:
# `ready=true`, or `ready=false` with the reason in a notice.
#
#   ASC_KEY_ID=… ASC_ISSUER_ID=… ruby scripts/app-store/ready.rb >> "$GITHUB_OUTPUT"
#
# A version with Apple must not be renamed or replaced, and a release whose
# "what's new" (listing.yml) is still the one on sale was not written for the
# store: it goes out on GitHub alone.
require_relative "asc"
require "yaml"

LOCALE = "en-US"

def skip(reason)
  warn "::notice::No App Store release: #{reason}"
  puts "ready=false"
  exit
end

app = ASC.get("/v1/apps?filter[bundleId]=#{ASC::BUNDLE_ID}")["data"].first or abort("No Dictate app in App Store Connect")
versions = ASC.get("/v1/apps/#{app['id']}/appStoreVersions?filter[platform]=MAC_OS&limit=50")["data"]
with_apple = versions.find do |v|
  %w[WAITING_FOR_REVIEW IN_REVIEW PENDING_APPLE_RELEASE PENDING_DEVELOPER_RELEASE PROCESSING_FOR_APP_STORE PROCESSING_FOR_DISTRIBUTION]
    .include?(v["attributes"]["appStoreState"])
end
skip("#{with_apple['attributes']['versionString']} is #{with_apple['attributes']['appStoreState']}") if with_apple

# An older version replaced by a newer one keeps the same state: the latest is the one on sale.
on_sale = versions.select { |v| v["attributes"]["appStoreState"] == "READY_FOR_SALE" }.max_by { |v| v["attributes"]["createdDate"] }
if on_sale
  published = ASC.get("/v1/appStoreVersions/#{on_sale['id']}/appStoreVersionLocalizations")["data"]
    .find { |l| l["attributes"]["locale"] == LOCALE }
  written = YAML.safe_load(File.read(File.join(__dir__, "listing.yml")))[LOCALE]["whats_new"]
  if published && published["attributes"]["whatsNew"].to_s.strip == written.strip
    skip("the what's new of listing.yml is still the one of #{on_sale['attributes']['versionString']}")
  end
end
puts "ready=true"

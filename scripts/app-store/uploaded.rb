# Succeeds when App Store Connect already holds this build: a job run again after
# its upload must not send it twice, Apple refuses a build number it has seen.
#
#   ASC_KEY_ID=… ASC_ISSUER_ID=… ruby scripts/app-store/uploaded.rb 1.0.0 245
require_relative "asc"

marketing, build_number = ARGV.fetch(0), ARGV.fetch(1)
app = ASC.get("/v1/apps?filter[bundleId]=#{ASC::BUNDLE_ID}")["data"].first or abort("No app for #{ASC::BUNDLE_ID}")
builds = ASC.get("/v1/builds?filter[app]=#{app['id']}&filter[version]=#{build_number}&filter[preReleaseVersion.version]=#{marketing}")["data"]
exit(builds.any? ? 0 : 3)

# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new do |t|
  t.pattern = "test/**/*_test.rb"
end

desc "Check Ruby formatting and lint without changing files"
task :lint do
  sh "rubocop"
end

desc "Apply safe Ruby layout corrections only"
task :format do
  sh "rubocop", "--only", "Layout", "--autocorrect"
end

desc "Run lint and the offline test suite"
task check: %i[lint test]
task default: :check

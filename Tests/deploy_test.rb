require 'minitest/autorun'
require_relative '../Tools/deploy'

class DeploymentTest < Minitest::Test
  def setup
    @internal = true
    @state = 'IN_BETA_TESTING'
    @processing = 'VALID'
    @writes = []
    @deployment = Deployment.new(self, '1.6.0', '264')
  end

  def request(path, filters = {}, payload = nil)
    if payload
      @writes << [path, payload]
      return
    end
    case path
    when 'betaGroups'
      assert_equal 'true', filters[:isInternalGroup]
      [{'id'=>'internal', 'attributes'=>{'name'=>Deployment::GROUP, 'isInternalGroup'=>@internal}}]
    when 'builds'
      assert_equal '264', filters[:version]
      assert_equal '1.6.0', filters['preReleaseVersion.version']
      assert_equal 'IOS', filters['preReleaseVersion.platform']
      if filters[:betaGroups]
        assert_equal 'internal', filters[:betaGroups]
        assert_equal 'b264', filters[:id]
        return [] unless @member
      end
      [{'id'=>'b264', 'attributes'=>{'processingState'=>@processing, 'expired'=>false}}]
    when 'builds/b264/buildBetaDetail'
      {'attributes'=>{'internalBuildState'=>@state}}
    else flunk path
    end
  end

  def test_automatic
    @processing = 'PROCESSING'
    refute_equal :available, @deployment.check(0)
    @processing = 'VALID'
    @member = true
    assert_equal :available, @deployment.check(30)
    assert_empty @writes
  end

  def test_fallback_requires_confirmation
    @state = 'READY_FOR_BETA_TESTING'
    @deployment.check(0)
    @deployment.check(89)
    assert_empty @writes
    @deployment.check(90)
    refute_equal :available, @deployment.check(120)
    @member = true
    refute_equal :available, @deployment.check(150)
    @state = 'IN_BETA_TESTING'
    assert_equal :available, @deployment.check(180)
    assert_equal [['betaGroups/internal/relationships/builds', {data: [{type:'builds', id:'b264'}]}]], @writes
  end

  def test_reject_external
    @internal = false
    assert_raises(RuntimeError) { @deployment.check(0) }
    assert_empty @writes
  end

  def test_blocked
    @state = 'MISSING_EXPORT_COMPLIANCE'
    assert_raises(RuntimeError) { @deployment.check(0) }
    @processing = 'INVALID'
    assert_raises(RuntimeError) { @deployment.check(30) }
    assert_empty @writes
  end

  def test_no_duplicate_upload
    assert_raises(RuntimeError) { @deployment.preflight }
    assert_empty @writes
  end
end

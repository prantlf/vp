fn version_and_publish(version string, commit bool, tag bool, opts &Opts) ! {
	ver, prod, log := create_version(version, commit, tag, opts)!
	if ver != '' {
		do_publish(ver, prod, log, opts)!
	}
}

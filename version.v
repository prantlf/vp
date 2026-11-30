import arrays { map_indexed }
import os { create, join_path_single, read_file }
import semver { Increment }
import strconv { atoi }
import strings { new_builder }
import prantlf.debug { rwd }
import prantlf.github { is_github }
import prantlf.osutil { ExecuteOpts, execute, execute_opt }
import prantlf.pcre { NoMatch, NoReplace, RegEx, pcre_compile }
import prantlf.semvut { next_prerelease, next_release }
import prantlf.strutil { last_line_not_empty, until_last_nth_line_not_empty }

const re_verline = pcre_compile(r'^version ((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)(?:-[.0-9A-Za-z-]+)?)',
	0)!
const re_prodline = pcre_compile(r'\(product ((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)))?\)', 0)!

fn create_version(version string, commit bool, tag bool, opts &Opts) !(string, string, string) {
	vlang, node, rust, _, vmod_dir := find_package_file(opts)
	if vmod_dir == '' && (!opts.changes || opts.bump) {
		return error('neither v.mod nor package.json nor Cargo.toml nor go.mod was found')
	}

	mode := if opts.dry_run {
		'd'
	} else {
		''
	}
	mut ver := ''
	mut prod := ''
	mut log := ''
	if opts.changes {
		mut extra_args := mode
		if opts.tag_prefix != 'v' {
			extra_args += ' -t "${opts.tag_prefix}"'
		}
		if opts.pre_release {
			extra_args += ' --pre-release'
		}
		if opts.pre_id != 'v' {
			extra_args += ' --pre-id "${opts.pre_id}"'
		}
		if opts.bump_major_0 {
			extra_args += ' --bump-major-0'
		}
		if opts.bump_product {
			extra_args += ' --bump-product'
		}
		if opts.nc_args.len > 0 {
			extra_args += ' ${opts.nc_args}'
		}
		out := execute_opt('newchanges -Nuv${extra_args}', ExecuteOpts{
			trim_trailing_whitespace: true
		})!
		log = until_last_nth_line_not_empty(out, 2)
		line := last_line_not_empty(out)
		if opts.verbose {
			println(out)
		} else {
			println(line)
		}
		if line.starts_with('no ') {
			msg := 'version not upgraded'
			if opts.failure {
				return error(msg)
			}
			println(msg)
			return '', '', ''
		}
		ver = if m := re_verline.exec(line, 0) {
			m.group_text(line, 1) or { panic(err) }
		} else {
			return error('unexpected output of newchanges: "${line}"')
		}
		prod = if m := re_prodline.exec(line, 0) {
			m.group_text(line, 1) or { '' }
		} else {
			''
		}
	} else {
		ver, prod = get_next_version(version, vmod_dir, opts.pre_id, opts.bump_major_0)!
	}

	mut re_vertxt := unsafe { &RegEx(nil) }
	mut re_vernum := unsafe { &RegEx(nil) }
	mut re_prodtxt := unsafe { &RegEx(nil) }
	mut re_prodnum := unsafe { &RegEx(nil) }
	if opts.bump || opts.bump_files.len > 0 {
		re_vertxt = pcre_compile(opts.version_detect, pcre.opt_caseless)!
		re_vernum = pcre_compile(opts.version_replace, 0)!
		re_prodtxt = pcre_compile(opts.product_detect, pcre.opt_caseless)!
		re_prodnum = pcre_compile(opts.product_replace, 0)!
	}
	if opts.bump {
		if vlang {
			vmod_file := join_path_single(vmod_dir, 'v.mod')
			update_version(vmod_file, re_vertxt, re_vernum, re_prodtxt, re_prodnum, ver, prod,
				true, opts)!
		}
		if node {
			set_package_version(ver, prod, vmod_dir, opts)!
		}
		if rust {
			set_cargo_version(ver, prod, vmod_dir, opts)!
		}
	}
	for bump_file in opts.bump_files {
		update_version(bump_file, re_vertxt, re_vernum, re_prodtxt, re_prodnum, ver, prod, true,
			opts)!
	}

	do_commit(ver, prod, commit, tag, opts)!

	return ver, prod, log
}

fn do_commit(ver string, prod string, commit bool, tag bool, opts &Opts) ! {
	mode := if opts.dry_run {
		' (dry-run)'
	} else {
		''
	}

	tagver := '${opts.tag_prefix}${ver}'
	label := if prod != '' {
		'${prod} (${ver})'
	} else {
		ver
	}

	if commit {
		if tag {
			mut out := execute_opt('git tag -l "${tagver}"', ExecuteOpts{
				trim_trailing_whitespace: true
			})!
			d.log_str(out)
			if out != '' {
				msg := 'tag ${tagver} already exists'
				if opts.failure {
					return error(msg)
				}
				println(msg)
				return
			}
			if prod != '' {
				out = execute_opt('git tag -l "${prod}"', ExecuteOpts{
					trim_trailing_whitespace: true
				})!
				d.log_str(out)
				if out != '' {
					msg := 'tag ${prod} already exists'
					if opts.failure {
						return error(msg)
					}
					println(msg)
					return
				}
			}
		}

		if opts.dry_run {
			product := if prod != '' {
				' (product ${prod})'
			} else {
				''
			}
			println('prepared version ${ver}${product} for committing${mode}')
			return
		}

		mut repo_url := ''
		commit_skip_ci := if opts.commit_skip_ci {
			repo_url = find_git_url()!
			if is_github(repo_url) {
				' [skip ci]'
			} else {
				''
			}
		} else {
			''
		}
		no_verify := if opts.verify {
			''
		} else {
			' --no-verify'
		}
		mut out := execute('git commit${no_verify} -am "${label}${commit_skip_ci}"')!
		d.log_str(out)
		eprintln('')

		if tag {
			tag_skip_ci := if opts.tag_skip_ci {
				repo_url = find_git_url()!
				if is_github(repo_url) {
					' [skip ci]'
				} else {
					''
				}
			} else {
				''
			}
			out = execute('git tag -a "${tagver}" -m "${label}${tag_skip_ci}"')!
			d.log_str(out)
			if prod != '' {
				out = execute('git tag -a "${prod}" -m "${label}${tag_skip_ci}"')!
				d.log_str(out)
			}

			println('prepared version ${label} for pushing')
		} else {
			println('prepared version ${label} for tagging')
		}
	} else {
		println('prepared version ${label} for committing${mode}')
	}
}

fn get_next_version(new_ver string, vmod_dir string, pre_id string, bump_major_0 bool) !(string, string) {
	if new_ver == '' {
		return error('updating the changelog was disabled, specify the new version on the command line')
	}

	ver, this_prod := get_current_version(vmod_dir)!
	prod := compute_next_product(this_prod)
	return if new_ver == 'pre' {
		if ver == '' {
			return error('package manifest contains no version')
		}
		orig_ver := semver.from(ver)!
		next_prerelease(orig_ver, pre_id).str(), prod
	} else if mut increment := get_increment(new_ver) {
		if ver == '' {
			return error('package manifest contains no version')
		}
		orig_ver := semver.from(ver)!
		if increment == Increment.major && orig_ver.major == 0 && !bump_major_0 {
			increment = Increment.minor
		}
		next_release(orig_ver, increment).str(), prod
	} else {
		semver.from(new_ver)!
		if ver == new_ver {
			return error('${new_ver} is the current version')
		}
		new_ver, prod
	}
}

fn get_increment(version string) ?Increment {
	return match version {
		'major' {
			Increment.major
		}
		'minor' {
			Increment.minor
		}
		'patch' {
			Increment.patch
		}
		else {
			none
		}
	}
}

fn compute_next_product(last_product string) string {
	if last_product == '' {
		return ''
	}

	mut parts := last_product.split('.')
	numbers := map_indexed(parts, fn (i int, part string) int {
		return atoi(part) or { 0 }
	})
	if numbers.len == 1 {
		parts[0] = (numbers[0] + 1).str()
	} else if numbers.len == 2 {
		if numbers[1] == 4 {
			parts[0] = (numbers[0] + 1).str()
			parts[1] = '1'
		} else {
			parts[1] = (numbers[1] + 1).str()
		}
	} else {
		parts[2] = (numbers[2] + 1).str()
	}
	next_product := parts.join('.')

	return next_product
}

fn update_version(file string, re_vertxt &RegEx, re_vernum &RegEx, re_prodtxt &RegEx, re_prodnum &RegEx, ver string, prod string, required bool, opts &Opts) ! {
	dfile := d.rwd(file)
	d.log('reading file "%s"', dfile)
	contents := read_file(file)!
	lines := contents.split_into_lines()
	mut builder := new_builder(contents.len)
	mut found_prod := false
	mut found_ver := false
	mut updated_prod := false
	mut updated_ver := false

	for line in lines {
		mut updated_line := line
		if !(updated_prod && updated_ver) {
			if re_prodtxt.contains(line, 0)! {
				if !updated_prod {
					if new_line := re_prodnum.replace(line, prod, 0) {
						if d.is_enabled() {
							d.log_str('product detected: "${line}"')
							d.log_str('product updated:  "${new_line}"')
						}
						updated_line = new_line
						updated_prod = true
					} else {
						if !(err is NoMatch || err is NoReplace) {
							return err
						}
					}
					found_prod = true
				}
			} else if re_vertxt.contains(line, 0)! {
				if !updated_ver {
					if new_line := re_vernum.replace(line, ver, 0) {
						if d.is_enabled() {
							d.log_str('version detected: "${line}"')
							d.log_str('version updated:  "${new_line}"')
						}
						updated_line = new_line
						updated_ver = true
					} else {
						if !(err is NoMatch || err is NoReplace) {
							return err
						}
					}
					found_ver = true
				}
			}
		}
		builder.writeln(updated_line)
	}

	if !updated_prod {
		rfile := rwd(file)
		if found_prod {
			msg := 'product ${prod} already exists in "${rfile}"'
			if opts.failure {
				return error(msg)
			}
			println(msg)
			return
		}
		d.log_str('file without a product number processed')
	}

	if !updated_ver {
		if required {
			rfile := rwd(file)
			if found_ver {
				msg := 'version ${ver} already exists in "${rfile}"'
				if opts.failure {
					return error(msg)
				}
				println(msg)
				return
			}
			return error('version not found in "${rfile}"')
		}
		d.log_str('skipping a file without a version number detected')
		return
	}

	if opts.verbose {
		mode := if opts.dry_run {
			' (dry-run)'
		} else {
			''
		}
		println('updated version in "${rwd(file)}"${mode}')
	}

	if !opts.dry_run {
		d.log('writing file "%s"', dfile)
		mut f := create(file)!
		defer {
			f.close()
		}
		data := unsafe { builder.reuse_as_plain_u8_array() }
		f.write(data)!
	}
}

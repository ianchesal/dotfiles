# Use Homebrew OpenSSL on macOS; system OpenSSL on Linux, except on images that ship no
# OpenSSL headers at all (see the gcw branch below).
# Homebrew's openssl@3 bottles require GLIBC_2.38+ which Debian 12 (glibc 2.36) does not have,
# causing build-time linker failures. System libssl-dev is glibc-compatible and sufficient.
if (( $+commands[brew] )); then
  if [[ "$OSTYPE" == darwin* ]]; then
    # macOS ships no OpenSSL; Homebrew's is required.
    if [[ -z "$HOMEBREW_OPENSSL_PREFIX" ]]; then
      export HOMEBREW_OPENSSL_PREFIX="$(brew --prefix openssl@3)"
    fi
    export RUBY_CONFIGURE_OPTS="--with-openssl-dir=$HOMEBREW_OPENSSL_PREFIX"
  else
    # Linux: point at system OpenSSL to avoid Homebrew's glibc requirement.
    #
    # --without-gmp for the same reason: ruby-build auto-detects Homebrew's gmp and
    # passes --with-gmp-dir, which puts -lgmp in SOLIBS. mkmf then builds its conftest
    # link line for the bundled extensions (zlib, stringio, bigdecimal, fiddle, ...)
    # from SOLIBS plus CONFIGURE_ARGS below, which carries no -L for Homebrew's lib
    # dir -- so -lgmp cannot resolve (Debian has no libgmp.so without libgmp-dev; on
    # linuxbrew boxes the .so exists but is unreachable without that -L) and every
    # bundled extension fails to configure, with ruby-build reporting only the
    # misleading "You have to install development tools first". gmp only accelerates
    # Bignum arithmetic, so dropping it is cheaper than coupling Ruby to a versioned
    # Cellar path that breaks on the next `brew upgrade gmp`.
    #
    # The Google Cloud Workstation image is the exception to --with-openssl-dir=/usr:
    # it ships no libssl-dev, so /usr/include/openssl does not exist and configure
    # cannot find OpenSSL at all. Its glibc is 2.39 -- past the GLIBC_2.38 floor that
    # ruled Homebrew's bottles out on Debian 12 -- so linuxbrew's openssl@3 is safe
    # there. DOTFILES_MACHINE comes from machine.zsh, which sorts before this file in
    # the zshrc.d glob; if it is ever unset we fall through to /usr, which is the right
    # default for every other Linux box. Use the opt/ symlink, never a Cellar path.
    ruby_openssl_dir=/usr
    if [[ "${DOTFILES_MACHINE:-}" == gcw ]]; then
      ruby_openssl_dir=/home/linuxbrew/.linuxbrew/opt/openssl@3
    fi
    export RUBY_CONFIGURE_OPTS="--with-openssl-dir=${ruby_openssl_dir} --without-gmp"
    unset ruby_openssl_dir

    # psych links libyaml, and on linuxbrew boxes the only libyaml lives under the
    # brew prefix -- which is not on the loader's default search path (no ldconfig
    # entry for it, no LD_LIBRARY_PATH). brew's compiler shim supplies the -L at
    # build time so configure succeeds, but nothing records a matching RUNPATH, so
    # the resulting psych.so dies at require time with
    #   libyaml-0.so.2: cannot open shared object file
    # and every YAML-dependent tool goes with it -- including bundler, which needs
    # psych to read gem checksums, so even `bundle update` fails.
    #
    # --with-libyaml-dir alone does NOT fix this: mkmf's dir_config turns it into
    # -I/-L for psych and nothing more, and ruby-build sets no rpath for libyaml
    # (it only does that for an OpenSSL it builds itself). The rpath has to be
    # asked for explicitly. It goes in as a configure variable (LDFLAGS=... is a
    # word autoconf accepts) rather than an exported LDFLAGS, so it reaches only
    # Ruby's build and not every other compile run from this shell; RbConfig then
    # carries it into native gem extensions too. Guarded on the .so actually being
    # present so Debian/WSL2 boxes without the brew formula keep using system
    # libyaml (already on the loader path). Use the opt/ symlink, never a Cellar
    # path -- see asdf/reinstall-ruby.sh, which bakes in the same rpath.
    ruby_libyaml_dir="$(brew --prefix libyaml 2>/dev/null)"
    if [[ -n "$ruby_libyaml_dir" && -e "$ruby_libyaml_dir/lib/libyaml-0.so.2" ]]; then
      export RUBY_CONFIGURE_OPTS="${RUBY_CONFIGURE_OPTS} --with-libyaml-dir=${ruby_libyaml_dir} LDFLAGS=-Wl,-rpath,${ruby_libyaml_dir}/lib"
    fi
    unset ruby_libyaml_dir

    # linuxbrew's ld (binutils formula) precedes the system ld on PATH but
    # doesn't search Debian's multiarch lib dir, so it can't resolve
    # libcrypt.so.1 (a transitive dependency of libruby.so) when native gem
    # extensions link against libruby. -rpath-link (not -L) is what GNU ld
    # actually consults to resolve a shared library's own indirect
    # dependencies. mkmf reads CONFIGURE_ARGS out of the environment, so this
    # covers bundler-driven builds and Mason's plain `gem install` calls alike
    # -- do NOT mirror it into a committed .bundle/config, which has no way to
    # express "Linux only" and would break native builds on macOS.
    export CONFIGURE_ARGS="--with-ldflags=-Wl,-rpath-link,/usr/lib/x86_64-linux-gnu"
  fi
fi

alias rake='noglob rake'                    # allows square brackts for rake task invocation
alias 'bin/rake'='noglob bin/rake'          # support use of binstub
alias brake='noglob bundle exec rake'       # execute the bundled rake gem
alias srake='noglob sudo rake'              # noglob must come before sudo
alias sbrake='noglob sudo bundle exec rake' # altogether now ...
alias be='noglob bundle exec'               # to be, or not to be...

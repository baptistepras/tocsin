INSTALL_DIR = /usr/local/bin

install: build
	cp build/app $(INSTALL_DIR)

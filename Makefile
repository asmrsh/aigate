.PHONY: build test check clean

build:
	asmr build

test:
	python3 -m unittest discover -s tests -p 'test_*.py' -v

check: build
	asff check src
	asff check --no-asm include
	asff format --check src
	asff format --check include

clean:
	rm -rf build

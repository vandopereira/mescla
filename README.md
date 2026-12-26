# Mescla

App de Mac para copiar uma pasta para outro disco **mesclando** com o que já lá está. O Finder oferece "Substituir", que apaga a pasta de destino; o Mescla copia só o que falta.

![Janela do Mescla depois de analisar duas pastas](docs/tela.png)

## Como funciona

1. Arrasta a pasta de origem e o disco (ou a pasta) de destino. O app mostra o caminho exato onde vai mesclar.
2. **Analisar** compara os dois lados sem alterar nada e mostra o que falta, o que é diferente e o que é igual.
3. Escolhe o que fazer com os arquivos diferentes:
   - manter o do destino (padrão)
   - ficar com o mais recente
   - substituir pelo da origem
   - manter os dois
4. **Copiar**. Se parares a meio, analisa de novo e ele continua com o que falta.

## O que garante

- Nunca apaga nada da origem.
- Cada arquivo só ganha o nome final depois de estar completo, por isso não ficam arquivos cortados.
- Uma versão substituída vai para o Lixo, a não ser que desligues essa opção.
- Se um arquivo do destino mudar depois da análise, não passa por cima dele.
- Pacotes como `.app` são tratados como um só item, sem misturar o interior de duas versões.

Se o app for forçado a fechar durante uma cópia, pode sobrar um arquivo oculto `.mescla-….partial` no destino. Pode ser apagado.

## Instalar

Precisa do macOS 13 ou mais recente. Funciona em Apple Silicon e Intel.

Com as ferramentas do Xcode instaladas:

```bash
git clone https://github.com/vandopereira/mescla.git
cd mescla
./scripts/build-app.sh
cp -R dist/Mescla.app /Applications/
open /Applications/Mescla.app
```

Quando houver uma versão em [Releases](../../releases), também podes baixar o `Mescla.zip` pronto. O app não é notarizado pela Apple, por isso o macOS bloqueia a primeira abertura do app baixado: vai a **Ajustes do Sistema > Privacidade e Segurança** e clica em **Abrir Mesmo Assim**.

Para publicar uma versão, envia uma etiqueta: `git tag v1.0.0 && git push origin v1.0.0`. O GitHub compila, testa e cria a release.

## Desenvolvimento

`Sources/MesclaCore` é o motor de comparação e cópia, sem interface. `Sources/Mescla` é a interface em SwiftUI. Os testes correm com `swift test`.
